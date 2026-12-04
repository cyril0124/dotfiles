// Mark the focused Herdr pane with a green dot in its label over Unix socket.
// Native C++ replacement for badge.py to keep pane.focused handling under ~1ms.

#include <fcntl.h>
#include <sys/file.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>

#include <cctype>
#include <cerrno>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <map>
#include <string>
#include <vector>

namespace {

const char* const kMarker = "\xF0\x9F\x9F\xA2";  // 🟢

// Compact SHA-256 implementation matching hashlib.sha256(socket_path).hexdigest()
// so existing state files stay seamlessly compatible.
std::string sha256_hex(const std::string& input) {
    static const uint32_t k[64] = {
        0x428a2f98u, 0x71374491u, 0xb5c0fbcfu, 0xe9b5dba5u, 0x3956c25bu, 0x59f111f1u, 0x923f82a4u, 0xab1c5ed5u,
        0xd807aa98u, 0x12835b01u, 0x243185beu, 0x550c7dc3u, 0x72be5d74u, 0x80deb1feu, 0x9bdc06a7u, 0xc19bf174u,
        0xe49b69c1u, 0xefbe4786u, 0x0fc19dc6u, 0x240ca1ccu, 0x2de92c6fu, 0x4a7484aau, 0x5cb0a9dcu, 0x76f988dau,
        0x983e5152u, 0xa831c66du, 0xb00327c8u, 0xbf597fc7u, 0xc6e00bf3u, 0xd5a79147u, 0x06ca6351u, 0x14292967u,
        0x27b70a85u, 0x2e1b2138u, 0x4d2c6dfcu, 0x53380d13u, 0x650a7354u, 0x766a0abbu, 0x81c2c92eu, 0x92722c85u,
        0xa2bfe8a1u, 0xa81a664bu, 0xc24b8b70u, 0xc76c51a3u, 0xd192e819u, 0xd6990624u, 0xf40e3585u, 0x106aa070u,
        0x19a4c116u, 0x1e376c08u, 0x2748774cu, 0x34b0bcb5u, 0x391c0cb3u, 0x4ed8aa4au, 0x5b9cca4fu, 0x682e6ff3u,
        0x748f82eeu, 0x78a5636fu, 0x84c87814u, 0x8cc70208u, 0x90befffau, 0xa4506cebu, 0xbef9a3f7u, 0xc67178f2u
    };

    uint32_t h[8] = {
        0x6a09e667u, 0xbb67ae85u, 0x3c6ef372u, 0xa54ff53au,
        0x510e527fu, 0x9b05688cu, 0x1f83d9abu, 0x5be0cd19u
    };

    std::vector<uint8_t> msg(input.begin(), input.end());
    uint64_t bit_len = static_cast<uint64_t>(msg.size()) * 8u;
    msg.push_back(0x80u);
    while ((msg.size() % 64u) != 56u) {
        msg.push_back(0x00u);
    }
    for (int i = 7; i >= 0; --i) {
        msg.push_back(static_cast<uint8_t>((bit_len >> (i * 8)) & 0xFFu));
    }

    auto rotr = [](uint32_t x, uint32_t n) -> uint32_t {
        return (x >> n) | (x << (32u - n));
    };

    for (size_t chunk = 0; chunk < msg.size(); chunk += 64u) {
        uint32_t w[64];
        for (int i = 0; i < 16; ++i) {
            size_t o = chunk + static_cast<size_t>(i) * 4u;
            w[i] = (static_cast<uint32_t>(msg[o]) << 24) |
                   (static_cast<uint32_t>(msg[o + 1]) << 16) |
                   (static_cast<uint32_t>(msg[o + 2]) << 8) |
                   static_cast<uint32_t>(msg[o + 3]);
        }
        for (int i = 16; i < 64; ++i) {
            uint32_t s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >> 3);
            uint32_t s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >> 10);
            w[i] = w[i - 16] + s0 + w[i - 7] + s1;
        }
        uint32_t a = h[0], b = h[1], c = h[2], d = h[3];
        uint32_t e = h[4], f = h[5], g = h[6], hh = h[7];
        for (int i = 0; i < 64; ++i) {
            uint32_t S1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25);
            uint32_t ch = (e & f) ^ ((~e) & g);
            uint32_t temp1 = hh + S1 + ch + k[i] + w[i];
            uint32_t S0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22);
            uint32_t maj = (a & b) ^ (a & c) ^ (b & c);
            uint32_t temp2 = S0 + maj;
            hh = g;
            g = f;
            f = e;
            e = d + temp1;
            d = c;
            c = b;
            b = a;
            a = temp1 + temp2;
        }
        h[0] += a; h[1] += b; h[2] += c; h[3] += d;
        h[4] += e; h[5] += f; h[6] += g; h[7] += hh;
    }

    static const char hex[] = "0123456789abcdef";
    std::string out(64, '0');
    for (int i = 0; i < 8; ++i) {
        for (int j = 0; j < 8; ++j) {
            out[static_cast<size_t>(i * 8 + j)] = hex[(h[i] >> ((7 - j) * 4)) & 0xFu];
        }
    }
    return out;
}

struct Json {
    enum Type { Null, Bool, Number, String, Array, Object };

    Type type = Null;
    bool boolean = false;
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

    bool has_string(const std::string& key) const {
        const Json* v = get(key);
        return v != nullptr && v->type == String;
    }

    std::string string_or(const std::string& key, const std::string& fallback = "") const {
        const Json* v = get(key);
        return (v != nullptr && v->type == String) ? v->str : fallback;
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

    bool skip_number(Json& out) {
        if (pos_ < s_.size() && s_[pos_] == '-') {
            ++pos_;
        }
        if (pos_ >= s_.size() || !std::isdigit(static_cast<unsigned char>(s_[pos_]))) {
            return false;
        }
        while (pos_ < s_.size() && std::isdigit(static_cast<unsigned char>(s_[pos_]))) {
            ++pos_;
        }
        if (pos_ < s_.size() && s_[pos_] == '.') {
            ++pos_;
            while (pos_ < s_.size() && std::isdigit(static_cast<unsigned char>(s_[pos_]))) {
                ++pos_;
            }
        }
        if (pos_ < s_.size() && (s_[pos_] == 'e' || s_[pos_] == 'E')) {
            ++pos_;
            if (pos_ < s_.size() && (s_[pos_] == '+' || s_[pos_] == '-')) {
                ++pos_;
            }
            while (pos_ < s_.size() && std::isdigit(static_cast<unsigned char>(s_[pos_]))) {
                ++pos_;
            }
        }
        out.type = Json::Number;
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
            return skip_number(out);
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

bool herdr_rpc(const std::string& sock_path, const std::string& method,
               const std::string& params_json, Json& resp) {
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

    std::string payload = "{\"id\":\"pane-focus-badge\",\"method\":" + json_quote(method) +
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
    char buf[16384];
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

bool read_file_all(const std::string& path, std::string& out) {
    int fd = ::open(path.c_str(), O_RDONLY);
    if (fd < 0) {
        return false;
    }
    out.clear();
    char buf[4096];
    while (true) {
        ssize_t n = ::read(fd, buf, sizeof(buf));
        if (n > 0) {
            out.append(buf, static_cast<size_t>(n));
        } else if (n < 0 && errno == EINTR) {
            continue;
        } else {
            break;
        }
    }
    ::close(fd);
    return true;
}

bool write_file_atomic(const std::string& tmp_path, const std::string& dst_path,
                       const std::string& content) {
    int fd = ::open(tmp_path.c_str(), O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (fd < 0) {
        return false;
    }
    size_t written = 0;
    while (written < content.size()) {
        ssize_t n = ::write(fd, content.data() + written, content.size() - written);
        if (n > 0) {
            written += static_cast<size_t>(n);
        } else if (n < 0 && errno == EINTR) {
            continue;
        } else {
            ::close(fd);
            ::unlink(tmp_path.c_str());
            return false;
        }
    }
    ::close(fd);
    if (::rename(tmp_path.c_str(), dst_path.c_str()) != 0) {
        ::unlink(tmp_path.c_str());
        return false;
    }
    return true;
}

struct Pane {
    std::string pane_id;
    std::string terminal_id;
    bool has_label = false;
    std::string label;
    bool has_title = false;
    std::string title;
};

std::string marked_label(bool has_label, const std::string& label) {
    if (!has_label || label.empty()) {
        return std::string(kMarker);
    }
    if (label.size() >= 2 && label.front() == '[' && label.back() == ']') {
        std::string title = label.substr(1, label.size() - 2);
        if (title.empty()) {
            return std::string("[") + kMarker + "]";
        }
        return std::string("[") + kMarker + " " + title + "]";
    }
    return std::string(kMarker) + " " + label;
}

bool rename_pane(const std::string& sock_path, const std::string& pane_id,
                 bool has_label, const std::string& label) {
    std::string label_json = (!has_label || label.empty()) ? "null" : json_quote(label);
    std::string params = "{\"pane_id\":" + json_quote(pane_id) + ",\"label\":" + label_json + "}";
    Json resp;
    if (!herdr_rpc(sock_path, "pane.rename", params, resp)) {
        return false;
    }
    const Json* err = resp.get("error");
    return err == nullptr || err->type == Json::Null;
}

bool sync_badge(const std::string& sock_path, const std::string& state_file,
                const std::string& tmp_file) {
    Json snap_resp;
    if (!herdr_rpc(sock_path, "session.snapshot", "{}", snap_resp)) {
        return false;
    }
    const Json* result = snap_resp.get("result");
    const Json* snapshot = (result != nullptr) ? result->get("snapshot") : nullptr;
    const Json* panes_json = (snapshot != nullptr) ? snapshot->get("panes") : nullptr;
    if (snapshot == nullptr || panes_json == nullptr || panes_json->type != Json::Array) {
        return false;
    }

    std::string focused_id = snapshot->string_or("focused_pane_id");
    std::vector<Pane> panes;
    panes.reserve(panes_json->arr.size());
    for (size_t i = 0; i < panes_json->arr.size(); ++i) {
        const Json& item = panes_json->arr[i];
        Pane p;
        p.pane_id = item.string_or("pane_id");
        p.terminal_id = item.string_or("terminal_id");
        if (item.has_string("label")) {
            p.has_label = true;
            p.label = item.string_or("label");
        }
        if (item.has_string("title")) {
            p.has_title = true;
            p.title = item.string_or("title");
        }
        panes.push_back(p);
    }

    Pane* focused = nullptr;
    for (size_t i = 0; i < panes.size(); ++i) {
        if (panes[i].pane_id == focused_id) {
            focused = &panes[i];
            break;
        }
    }

    std::string state_raw;
    if (read_file_all(state_file, state_raw)) {
        Json prev_badge;
        JsonParser parser(state_raw);
        if (parser.parse(prev_badge) && prev_badge.type == Json::Object) {
            std::string prev_tid = prev_badge.string_or("terminal_id");
            std::string prev_marked = prev_badge.string_or("marked");
            bool prev_has_label = prev_badge.has_string("label");
            std::string prev_orig_label = prev_badge.string_or("label");

            Pane* prev_pane = nullptr;
            for (size_t i = 0; i < panes.size(); ++i) {
                if (panes[i].terminal_id == prev_tid) {
                    prev_pane = &panes[i];
                    break;
                }
            }

            if (prev_pane != nullptr && prev_pane->has_label && prev_pane->label == prev_marked) {
                bool badge_is_current = (prev_pane == focused) &&
                                        (!prev_pane->has_title || prev_pane->title.empty()) &&
                                        (prev_marked == marked_label(prev_has_label, prev_orig_label));
                if (badge_is_current) {
                    return true;
                }
                if (!rename_pane(sock_path, prev_pane->pane_id, prev_has_label, prev_orig_label)) {
                    return false;
                }
                prev_pane->has_label = prev_has_label && !prev_orig_label.empty();
                prev_pane->label = prev_pane->has_label ? prev_orig_label : "";
            }
        }
        ::unlink(state_file.c_str());
    }

    // Agent-reported titles take precedence over manual labels in Herdr.
    if (focused == nullptr || (focused->has_title && !focused->title.empty())) {
        return true;
    }

    std::string marked = marked_label(focused->has_label, focused->label);
    std::string label_json = focused->has_label ? json_quote(focused->label) : "null";
    std::string badge_json = "{\"terminal_id\":" + json_quote(focused->terminal_id) +
                             ",\"label\":" + label_json +
                             ",\"marked\":" + json_quote(marked) + "}";
    if (!write_file_atomic(tmp_file, state_file, badge_json)) {
        return false;
    }
    return rename_pane(sock_path, focused_id, true, marked);
}

}  // namespace

int main() {
    const char* state_dir_env = std::getenv("HERDR_PLUGIN_STATE_DIR");
    const char* sock_env = std::getenv("HERDR_SOCKET_PATH");
    if (state_dir_env == nullptr || *state_dir_env == '\0' ||
        sock_env == nullptr || *sock_env == '\0') {
        return 1;
    }

    std::string state_dir(state_dir_env);
    std::string sock_path(sock_env);
    ::mkdir(state_dir.c_str(), 0755);

    std::string session = sha256_hex(sock_path);
    std::string state_file = state_dir + "/" + session + ".json";
    std::string tmp_file = state_dir + "/" + session + ".tmp";
    std::string lock_file = state_dir + "/" + session + ".lock";

    int lock_fd = ::open(lock_file.c_str(), O_CREAT | O_WRONLY | O_APPEND, 0644);
    if (lock_fd < 0) {
        return 1;
    }
    while (::flock(lock_fd, LOCK_EX) != 0) {
        if (errno != EINTR) {
            ::close(lock_fd);
            return 1;
        }
    }

    bool ok = sync_badge(sock_path, state_file, tmp_file);
    ::flock(lock_fd, LOCK_UN);
    ::close(lock_fd);
    return ok ? 0 : 1;
}
