-- The requests of a terminal of the UI terminal (Neovim): the cursor of a
-- request is in the data of TermRequest, which Vim script does not see.
local M = {}

-- Give the requests of the terminal {bufnr} to
-- goda_term#ui#terminal#_term_request(): its sequence and the cursor of the
-- terminal ({row of the buffer, cell from 0}).
function M.watch(bufnr, group)
  vim.api.nvim_create_autocmd('TermRequest', {
    group = group,
    buffer = bufnr,
    callback = function(ev)
      local data = type(ev.data) == 'table' and ev.data or {}
      vim.fn['goda_term#ui#terminal#_term_request'](
        bufnr, data.sequence or vim.v.termrequest, data.cursor or {})
    end,
  })
end

return M
