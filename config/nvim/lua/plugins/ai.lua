local config = require("lua.config")

local enabled = false
local provider = config.ai_provider

local throttle = 300
local debounce = 200
local provider_option = ""
local context_window = 16000
do
    if provider == "codestral" then
        enabled = os.getenv("CODESTRAL_API_KEY") ~= nil
        provider_option = "codestral"

        -- `codestral` is free to use, so feel free to remove the throttle and debounce
        throttle = 100
        debounce = 100
        context_window = context_window * 2
    elseif provider == "deepseek" then
        enabled = os.getenv("DEEPSEEK_API_KEY") ~= nil
        provider_option = "openai_fim_compatible"
    end
end

vim.notify(string.format("[minuet-ai.nvim] provider: %s, enabled: %s", provider, tostring(enabled)), vim.log.levels.INFO)
vim.g.minuet_ai_enabled = enabled

return {
    {
        'milanglacier/minuet-ai.nvim',
        enabled = enabled,
        event = "BufReadPre",
        opts = {
            -- virtualtext = {
            --     auto_trigger_ft = { "lua" },
            --     keymap = {
            --         accept = "<Tab>",
            --         accept_line = "<A-a>",
            --         accept_word = "<A-w>",
            --         prev = "<A-[>",
            --         next = "<A-]>",
            --         dismiss = "<A-e>",
            --     },
            --     show_on_completion_menu = true,
            -- },

            -- Only send the request every x milliseconds, use 0 to disable.
            throttle = throttle,
            -- Only send the request after x milliseconds of inactivity, use 0 to disable.
            debounce = debounce,

            -- Keep minuet in blink/cmp sources, but never auto-invoke.
            -- Manual still works via make_blink_map / make_cmp_map.
            blink = { enable_auto_complete = false },
            cmp = { enable_auto_complete = false },

            request_timeout = 5,
            n_completions = 3,

            -- the maximum total characters of the context before and after the cursor
            -- 16000 characters typically equate to approximately 4,000 tokens for
            -- LLMs.
            context_window = context_window,

            provider = provider_option,
            provider_options = {
                codestral = {
                    optional = {
                        max_tokens = 256,
                        stop = { "\n\n" },
                        top_p = 0.9,
                    },
                },

                openai_fim_compatible = {
                    optional = {
                        max_tokens = 256,
                        stop = { "\n\n" },
                    },
                },
            },
        }
    },
}
