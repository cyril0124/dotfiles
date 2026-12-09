// Focus neighboring pane with unzoom and spatial wrap over Herdr's Unix socket.
//
// Usage: pane-focus-wrap left|right|up|down
//
// 1. Query pane.neighbor (returns neighbor_pane_id and full unzoomed layout).
// 2. If layout.zoomed is true, send pane.zoom(mode="off").
// 3. Focus neighbor_pane_id if present; otherwise wrap to the opposite edge
//    (preferring panes overlapping on the perpendicular axis).

#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>

#include <cctype>
#include <cerrno>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <limits>
#include <map>
#include <string>
#include <vector>

namespace {

// Minimal recursive-descent JSON value/parser sufficient for Herdr RPC responses.
struct Json {
    enum Type { Null, Bool, Int, String, Array, Object };

    Type type = Null;
    bool boolean = false;
    long long integer = 0;
    std::string str;
    std::vector<Json> arr;
    std::map<std::string, Json> obj;

    const Json* get(const std::string& key) const {
        if (type != Object) {
            return nullptr;
        }
        std::map<std::string, Json>::const_iterator it = obj.find(key);
        return it == obj.end() ? nullptr : &it->second;
    }

    std::string string_or(const std::string& fallback = "") const {
        return type == String ? str : fallback;
    }

    long long int_or(long long fallback = 0) const {
        return type == Int ? integer : fallback;
    }

    bool bool_or(bool fallback = false) const {
        return type == Bool ? boolean : fallback;
    }
};

class JsonParser {
public:
    explicit JsonParser(const std::string& input) : s_(input), pos_(0) {}

    bool parse(Json& out) {
        skip_ws();
        if (!parse_value(out)) {
            return false;
        }
        skip_ws();
        return pos_ == s_.size();
    }

private:
    const std::string& s_;
    size_t pos_;

    void skip_ws() {
        while (pos_ < s_.size() && std::isspace(static_cast<unsigned char>(s_[pos_]))) {
            ++pos_;
        }
    }

    bool match(const char* lit) {
        size_t len = std::strlen(lit);
        if (s_.compare(pos_, len, lit) == 0) {
            pos_ += len;
            return true;
        }
        return false;
    }

    static void append_utf8(std::string& out, unsigned int cp) {
        if (cp <= 0x7F) {
            out.push_back(static_cast<char>(cp));
        } else if (cp <= 0x7FF) {
            out.push_back(static_cast<char>(0xC0 | (cp >> 6)));
            out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
        } else if (cp <= 0xFFFF) {
            out.push_back(static_cast<char>(0xE0 | (cp >> 12)));
            out.push_back(static_cast<char>(0x80 | ((cp >> 6) & 0x3F)));
            out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
        } else {
            out.push_back(static_cast<char>(0xF0 | (cp >> 18)));
            out.push_back(static_cast<char>(0x80 | ((cp >> 12) & 0x3F)));
            out.push_back(static_cast<char>(0x80 | ((cp >> 6) & 0x3F)));
            out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
        }
    }

    bool parse_hex4(unsigned int& out) {
        if (pos_ + 4 > s_.size()) {
            return false;
        }
        unsigned int val = 0;
        for (int i = 0; i < 4; ++i) {
            char c = s_[pos_++];
            val <<= 4;
            if (c >= '0' && c <= '9') {
                val |= static_cast<unsigned int>(c - '0');
            } else if (c >= 'a' && c <= 'f') {
                val |= static_cast<unsigned int>(c - 'a' + 10);
            } else if (c >= 'A' && c <= 'F') {
                val |= static_cast<unsigned int>(c - 'A' + 10);
            } else {
                return false;
            }
        }
        out = val;
        return true;
    }

    bool parse_string(std::string& out) {
        if (pos_ >= s_.size() || s_[pos_] != '"') {
            return false;
        }
        ++pos_;
        out.clear();
        while (pos_ < s_.size()) {
            char c = s_[pos_++];
            if (c == '"') {
                return true;
            }
            if (c != '\\') {
                out.push_back(c);
                continue;
            }
            if (pos_ >= s_.size()) {
                return false;
            }
            char esc = s_[pos_++];
            switch (esc) {
                case '"': out.push_back('"'); break;
                case '\\': out.push_back('\\'); break;
                case '/': out.push_back('/'); break;
                case 'b': out.push_back('\b'); break;
                case 'f': out.push_back('\f'); break;
                case 'n': out.push_back('\n'); break;
                case 'r': out.push_back('\r'); break;
                case 't': out.push_back('\t'); break;
                case 'u': {
                    unsigned int cp = 0;
                    if (!parse_hex4(cp)) {
                        return false;
                    }
                    if (cp >= 0xD800 && cp <= 0xDBFF && pos_ + 2 <= s_.size() &&
                        s_[pos_] == '\\' && s_[pos_ + 1] == 'u') {
                        pos_ += 2;
                        unsigned int low = 0;
                        if (!parse_hex4(low)) {
                            return false;
                        }
                        if (low >= 0xDC00 && low <= 0xDFFF) {
                            cp = 0x10000 + (((cp - 0xD800) << 10) | (low - 0xDC00));
                        }
                    }
                    append_utf8(out, cp);
                    break;
                }
                default:
                    return false;
            }
        }
        return false;
    }

    bool parse_number(Json& out) {
        size_t start = pos_;
        if (pos_ < s_.size() && s_[pos_] == '-') {
            ++pos_;
        }
        if (pos_ >= s_.size() || !std::isdigit(static_cast<unsigned char>(s_[pos_]))) {
            return false;
        }
        while (pos_ < s_.size() && std::isdigit(static_cast<unsigned char>(s_[pos_]))) {
            ++pos_;
        }
        bool is_float = false;
        if (pos_ < s_.size() && s_[pos_] == '.') {
            is_float = true;
            ++pos_;
            while (pos_ < s_.size() && std::isdigit(static_cast<unsigned char>(s_[pos_]))) {
                ++pos_;
            }
        }
        if (pos_ < s_.size() && (s_[pos_] == 'e' || s_[pos_] == 'E')) {
            is_float = true;
            ++pos_;
            if (pos_ < s_.size() && (s_[pos_] == '+' || s_[pos_] == '-')) {
                ++pos_;
            }
            while (pos_ < s_.size() && std::isdigit(static_cast<unsigned char>(s_[pos_]))) {
                ++pos_;
            }
        }
        out.type = Json::Int;
        if (is_float) {
            out.integer = static_cast<long long>(std::strtod(s_.c_str() + start, nullptr));
        } else {
            out.integer = std::strtoll(s_.c_str() + start, nullptr, 10);
        }
        return true;
    }

    bool parse_array(Json& out) {
        ++pos_;
        out.type = Json::Array;
        out.arr.clear();
        skip_ws();
        if (pos_ < s_.size() && s_[pos_] == ']') {
            ++pos_;
            return true;
        }
        while (pos_ < s_.size()) {
            Json elem;
            skip_ws();
            if (!parse_value(elem)) {
                return false;
            }
            out.arr.push_back(elem);
            skip_ws();
            if (pos_ < s_.size() && s_[pos_] == ',') {
                ++pos_;
                continue;
            }
            if (pos_ < s_.size() && s_[pos_] == ']') {
                ++pos_;
                return true;
            }
            return false;
        }
        return false;
    }

    bool parse_object(Json& out) {
        ++pos_;
        out.type = Json::Object;
        out.obj.clear();
        skip_ws();
        if (pos_ < s_.size() && s_[pos_] == '}') {
            ++pos_;
            return true;
        }
        while (pos_ < s_.size()) {
            skip_ws();
            std::string key;
            if (!parse_string(key)) {
                return false;
            }
            skip_ws();
            if (pos_ >= s_.size() || s_[pos_] != ':') {
                return false;
            }
            ++pos_;
            skip_ws();
            Json val;
            if (!parse_value(val)) {
                return false;
            }
            out.obj[key] = val;
            skip_ws();
            if (pos_ < s_.size() && s_[pos_] == ',') {
                ++pos_;
                continue;
            }
            if (pos_ < s_.size() && s_[pos_] == '}') {
                ++pos_;
                return true;
            }
            return false;
        }
        return false;
    }

    bool parse_value(Json& out) {
        if (pos_ >= s_.size()) {
            return false;
        }
        char c = s_[pos_];
        if (c == '"') {
            out.type = Json::String;
            return parse_string(out.str);
        }
        if (c == '{') {
            return parse_object(out);
        }
        if (c == '[') {
            return parse_array(out);
        }
        if (c == 't' && match("true")) {
            out.type = Json::Bool;
            out.boolean = true;
            return true;
        }
        if (c == 'f' && match("false")) {
            out.type = Json::Bool;
            out.boolean = false;
            return true;
        }
        if (c == 'n' && match("null")) {
            out.type = Json::Null;
            return true;
        }
        if (c == '-' || std::isdigit(static_cast<unsigned char>(c))) {
            return parse_number(out);
        }
        return false;
    }
};

std::string json_quote(const std::string& input) {
    std::string out;
    out.reserve(input.size() + 2);
    out.push_back('"');
    for (size_t i = 0; i < input.size(); ++i) {
        unsigned char c = static_cast<unsigned char>(input[i]);
        switch (c) {
            case '"': out += "\\\""; break;
            case '\\': out += "\\\\"; break;
            case '\b': out += "\\b"; break;
            case '\f': out += "\\f"; break;
            case '\n': out += "\\n"; break;
            case '\r': out += "\\r"; break;
            case '\t': out += "\\t"; break;
            default:
                if (c < 0x20) {
                    char buf[7];
                    std::snprintf(buf, sizeof(buf), "\\u%04x", c);
                    out += buf;
                } else {
                    out.push_back(static_cast<char>(c));
                }
                break;
        }
    }
    out.push_back('"');
    return out;
}

std::string resolve_socket_path() {
    const char* env_sock = std::getenv("HERDR_SOCKET_PATH");
    if (env_sock != nullptr && *env_sock != '\0') {
        return std::string(env_sock);
    }
    const char* xdg = std::getenv("XDG_CONFIG_HOME");
    if (xdg != nullptr && *xdg != '\0') {
        return std::string(xdg) + "/herdr/herdr.sock";
    }
    const char* home = std::getenv("HOME");
    if (home != nullptr && *home != '\0') {
        return std::string(home) + "/.config/herdr/herdr.sock";
    }
    return "";
}

bool herdr_rpc(const std::string& sock_path, const std::string& method,
               const std::string& params_json, Json& resp) {
    if (sock_path.empty()) {
        return false;
    }
    int fd = ::socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) {
        return false;
    }

    struct sockaddr_un addr;
    std::memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
#ifdef __APPLE__
    addr.sun_len = sizeof(addr);
#endif
    if (sock_path.size() >= sizeof(addr.sun_path)) {
        ::close(fd);
        return false;
    }
    std::memcpy(addr.sun_path, sock_path.c_str(), sock_path.size() + 1);

    if (::connect(fd, reinterpret_cast<struct sockaddr*>(&addr), sizeof(addr)) != 0) {
        ::close(fd);
        return false;
    }

    std::string payload = "{\"id\":\"pane-focus-wrap\",\"method\":" + json_quote(method) +
                          ",\"params\":" + params_json + "}\n";
    size_t sent = 0;
    while (sent < payload.size()) {
        ssize_t n = ::write(fd, payload.data() + sent, payload.size() - sent);
        if (n > 0) {
            sent += static_cast<size_t>(n);
        } else if (n < 0 && errno == EINTR) {
            continue;
        } else {
            ::close(fd);
            return false;
        }
    }

    std::string raw;
    char buf[8192];
    while (raw.find('\n') == std::string::npos) {
        ssize_t n = ::read(fd, buf, sizeof(buf));
        if (n > 0) {
            raw.append(buf, static_cast<size_t>(n));
        } else if (n < 0 && errno == EINTR) {
            continue;
        } else {
            break;
        }
    }
    ::close(fd);

    size_t nl = raw.find('\n');
    if (nl != std::string::npos) {
        raw.resize(nl);
    }
    JsonParser parser(raw);
    return parser.parse(resp);
}

struct PaneRect {
    std::string pane_id;
    long long x = 0;
    long long y = 0;
    long long w = 0;
    long long h = 0;
};

bool ranges_overlap(long long a0, long long a1, long long b0, long long b1) {
    return a0 < b1 && a1 > b0;
}

long long wrap_sort_key(const PaneRect& p, const std::string& direction) {
    if (direction == "left") {
        return -(p.x + p.w);
    }
    if (direction == "right") {
        return p.x;
    }
    if (direction == "up") {
        return -(p.y + p.h);
    }
    return p.y;
}

std::string find_wrap_target(const Json& layout, const std::string& focused_id,
                             const std::string& direction) {
    const Json* panes_json = layout.get("panes");
    if (panes_json == nullptr || panes_json->type != Json::Array) {
        return "";
    }

    std::vector<PaneRect> panes;
    panes.reserve(panes_json->arr.size());
    const PaneRect* focused = nullptr;

    for (size_t i = 0; i < panes_json->arr.size(); ++i) {
        const Json& item = panes_json->arr[i];
        const Json* pid = item.get("pane_id");
        if (pid == nullptr || pid->type != Json::String || pid->str.empty()) {
            continue;
        }
        PaneRect pr;
        pr.pane_id = pid->str;
        const Json* rect = item.get("rect");
        if (rect != nullptr) {
            if (const Json* v = rect->get("x")) pr.x = v->int_or();
            if (const Json* v = rect->get("y")) pr.y = v->int_or();
            if (const Json* v = rect->get("width")) pr.w = v->int_or();
            if (const Json* v = rect->get("height")) pr.h = v->int_or();
        }
        panes.push_back(pr);
    }

    for (size_t i = 0; i < panes.size(); ++i) {
        if (panes[i].pane_id == focused_id) {
            focused = &panes[i];
            break;
        }
    }
    if (focused == nullptr) {
        return "";
    }

    bool horizontal = (direction == "left" || direction == "right");
    bool has_primary = false;
    long long best_primary_key = std::numeric_limits<long long>::max();
    std::string best_primary_id;

    bool has_fallback = false;
    long long best_fallback_key = std::numeric_limits<long long>::max();
    std::string best_fallback_id;

    for (size_t i = 0; i < panes.size(); ++i) {
        const PaneRect& p = panes[i];
        if (p.pane_id == focused_id) {
            continue;
        }
        long long key = wrap_sort_key(p, direction);
        bool overlap = horizontal ? ranges_overlap(p.y, p.y + p.h, focused->y, focused->y + focused->h)
                                  : ranges_overlap(p.x, p.x + p.w, focused->x, focused->x + focused->w);
        if (overlap) {
            if (!has_primary || key < best_primary_key) {
                has_primary = true;
                best_primary_key = key;
                best_primary_id = p.pane_id;
            }
        }
        if (!has_fallback || key < best_fallback_key) {
            has_fallback = true;
            best_fallback_key = key;
            best_fallback_id = p.pane_id;
        }
    }

    return has_primary ? best_primary_id : best_fallback_id;
}

}  // namespace

int main(int argc, char** argv) {
    if (argc != 2) {
        std::fprintf(stderr, "usage: pane-focus-wrap left|right|up|down\n");
        return 2;
    }
    std::string direction(argv[1]);
    if (direction != "left" && direction != "right" && direction != "up" && direction != "down") {
        std::fprintf(stderr, "usage: pane-focus-wrap left|right|up|down\n");
        return 2;
    }

    std::string sock_path = resolve_socket_path();
    if (sock_path.empty()) {
        std::fprintf(stderr, "pane-focus-wrap: HERDR_SOCKET_PATH not set\n");
        return 1;
    }

    Json neighbor_resp;
    if (!herdr_rpc(sock_path, "pane.neighbor",
                   "{\"direction\":" + json_quote(direction) + "}", neighbor_resp)) {
        std::fprintf(stderr, "pane-focus-wrap: pane.neighbor failed\n");
        return 1;
    }
    if (neighbor_resp.get("error") != nullptr && neighbor_resp.get("error")->type != Json::Null) {
        std::fprintf(stderr, "pane-focus-wrap: pane.neighbor returned error\n");
        return 1;
    }

    const Json* result = neighbor_resp.get("result");
    const Json* node = (result != nullptr && result->get("neighbor") != nullptr)
                           ? result->get("neighbor")
                           : result;
    if (node == nullptr || node->type != Json::Object) {
        return 0;
    }

    Json fallback_layout_resp;
    const Json* layout = node->get("layout");
    if (layout == nullptr || layout->type != Json::Object) {
        if (herdr_rpc(sock_path, "pane.layout", "{}", fallback_layout_resp)) {
            const Json* lr = fallback_layout_resp.get("result");
            layout = (lr != nullptr) ? lr->get("layout") : nullptr;
        }
    }

    bool zoomed = (layout != nullptr && layout->get("zoomed") != nullptr)
                      ? layout->get("zoomed")->bool_or(false)
                      : false;
    if (zoomed) {
        Json zoom_resp;
        herdr_rpc(sock_path, "pane.zoom", "{\"mode\":\"off\"}", zoom_resp);
    }

    std::string target;
    if (const Json* nid = node->get("neighbor_pane_id")) {
        target = nid->string_or();
    }
    bool has_neighbor = !target.empty();

    if (!has_neighbor && layout != nullptr) {
        std::string focused_id;
        if (const Json* pid = node->get("pane_id")) {
            focused_id = pid->string_or();
        }
        if (focused_id.empty()) {
            if (const Json* fpid = layout->get("focused_pane_id")) {
                focused_id = fpid->string_or();
            }
        }
        if (!focused_id.empty()) {
            target = find_wrap_target(*layout, focused_id, direction);
            if (target == focused_id) {
                target.clear();
            }
        }
    }

    if (target.empty()) {
        return 0;
    }

    // Prefer pane.focus_direction for direct neighbors so Herdr emits
    // terminal focus events (CSI O/I); pane.focus skips them.
    const char* method = has_neighbor ? "pane.focus_direction" : "pane.focus";
    std::string params = has_neighbor
                             ? ("{\"direction\":" + json_quote(direction) + "}")
                             : ("{\"pane_id\":" + json_quote(target) + "}");
    Json focus_resp;
    if (!herdr_rpc(sock_path, method, params, focus_resp)) {
        std::fprintf(stderr, "pane-focus-wrap: %s failed\n", method);
        return 1;
    }
    if (focus_resp.get("error") != nullptr && focus_resp.get("error")->type != Json::Null) {
        std::fprintf(stderr, "pane-focus-wrap: %s returned error\n", method);
        return 1;
    }
    return 0;
}
