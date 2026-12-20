local helper = dofile(vim.env.NVIM_TEST_REPO .. '/tests/nvim/helpers.lua')
-- A stale key must not re-enable network completion.
vim.env.DEEPSEEK_API_KEY = 'disabled-provider-regression'
helper.start()
local plugins = require('lazy.core.config').plugins
assert(not plugins['minuet-ai.nvim'], 'DeepSeek completion is still enabled')
vim.cmd.edit(vim.env.NVIM_TEST_TMP .. '/completion.lua')
vim.api.nvim_exec_autocmds('InsertEnter', { buffer = 0 })
assert(not package.loaded['minuet'], 'Minuet loaded when opening or editing a file')
assert(plugins['blink.cmp'] and plugins['blink.cmp']._.loaded, 'ordinary completion did not load')
helper.check_errors()
print('completion: DeepSeek disabled with a stale key; ordinary completion loads')
