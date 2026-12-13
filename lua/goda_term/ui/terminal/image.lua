-- The images of the job of a terminal in Neovim
-- (|goda-term-ui-terminal-images|): the shim writes them as kitty's
-- Unicode placeholders in the terminal, and sends their APC (a virtual
-- placement, U=1) here by TermRequest; it goes on to the terminal of
-- Neovim with nvim_ui_send(), which draws the image at the placeholders.
-- It needs a terminal that draws them (kitty, Ghostty, ng), with 24-bit
-- colors ('termguicolors' in a terminal: the id is a color).

local M = {}

-- The size of a cell in pixels, from the answer to CSI 16t ({width,
-- height}); nil until then.
local cell = nil
local querying = false

-- The ids of the images of each buffer ({id = true}: the frames of a video
-- keep one), deleted from the terminal when it is wiped out.
local images = {}

-- A UI on a terminal, with 24-bit colors (the image id): rgb, which a GUI
-- with stdout_tty has (ng: it has no 'termguicolors'), or 'termguicolors'
-- (a terminal UI has no rgb yet when the init file sets it).
local function has_tty()
  for _, ui in ipairs(vim.api.nvim_list_uis()) do
    if ui.stdout_tty and (ui.rgb or vim.o.termguicolors) then
      return true
    end
  end
  return false
end

-- Asks the terminal the size of a cell (CSI 16t), once: the answer comes
-- later.
local function query()
  if cell or querying or not (vim.tty and vim.tty.request) then
    return
  end
  querying = true
  vim.tty.request('\27[16t', {
    timeout = 1000,
    on_timeout = function()
      querying = false
    end,
  }, function(resp)
    local h, w = resp:match('^\27%[6;(%d+);(%d+)t$')
    if not h then
      return false
    end
    cell = { tonumber(w), tonumber(h) }
    querying = false
    return true
  end)
end

--- How the images are shown (goda_term#ui#terminal#image#info()): not at
-- all (an empty dict) without a terminal to draw them in 24-bit colors;
-- the size of a cell is 10x20 until the terminal tells it.
function M.info()
  if not has_tty() then
    return vim.empty_dict()
  end
  query()
  return { editor = 'nvim', cell = cell or { 10, 20 } }
end

local function wipe(bufnr)
  for id in pairs(images[bufnr] or {}) do
    vim.api.nvim_ui_send(('\27_Ga=d,d=I,i=%d,q=2\27\\'):format(id))
  end
  images[bufnr] = nil
end

--- Sends the APC of the shim (body: from "G", without its end) of the
-- terminal bufnr to the terminal of Neovim.
function M.send(bufnr, body)
  local control = body:match('^G([^;]*)') or ''
  local id = control:match('i=(%d+)')
  if id and control:match('a=T') then
    if not images[bufnr] then
      images[bufnr] = {}
      vim.api.nvim_create_autocmd('BufWipeout', {
        buffer = bufnr,
        once = true,
        callback = function()
          wipe(bufnr)
        end,
      })
    end
    images[bufnr][tonumber(id)] = true
  end
  vim.api.nvim_ui_send('\27_' .. body .. '\27\\')
end

return M
