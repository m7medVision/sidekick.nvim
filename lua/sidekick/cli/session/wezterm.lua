local Config = require("sidekick.config")
local Util = require("sidekick.util")

---@class sidekick.cli.muxer.WezTerm: sidekick.cli.Session
---@field wezterm_pane_id integer
---@field wezterm_tab_id? integer
---@field wezterm_window_id? integer
---@field wezterm_workspace? string
local M = {}
M.__index = M

---@param pane_id integer|string
local function state_key(pane_id)
  return "wezterm-pane-" .. tostring(pane_id)
end

---@param cwd? string
---@return string?
local function normalize_cwd(cwd)
  if not cwd or cwd == "" then
    return cwd
  end
  local ok, path = pcall(vim.uri_to_fname, cwd)
  if ok and path then
    return vim.fs.normalize(path)
  end
  return vim.fs.normalize((cwd:gsub("^file://[^/]*", "")))
end

---@param pane sidekick.wezterm.Pane
---@return sidekick.cli.session.State
local function state_from_pane(pane)
  return {
    id = "wezterm: " .. pane.pane_id,
    cwd = pane.cwd,
    mux_session = pane.workspace,
    wezterm_pane_id = pane.pane_id,
    wezterm_tab_id = pane.tab_id,
    wezterm_window_id = pane.window_id,
    wezterm_workspace = pane.workspace,
  }
end

---@return sidekick.cli.terminal.Cmd?
function M:attach() end

function M:init()
  if self.started then
    self.external = true
  else
    self.external = vim.env.WEZTERM_PANE and Config.cli.mux.create ~= "terminal"
  end
  self.priority = self.external and 10 or 50
end

---@return sidekick.cli.terminal.Cmd?
function M:start()
  if not self.external then
    self.backend = "terminal"
    return {
      cmd = vim.deepcopy(self.tool.cmd),
      env = vim.deepcopy(self.tool.env),
    }
  elseif Config.cli.mux.create == "window" then
    local cmd = { "wezterm", "cli", "spawn", "--new-window", "--cwd", self.cwd, "--workspace", self.sid }
    self:add_cmd(cmd)
    self:spawn(cmd)
    Util.info(("Started **%s** in a new WezTerm window"):format(self.tool.name))
  elseif Config.cli.mux.create == "split" then
    local cmd = { "wezterm", "cli", "split-pane", "--cwd", self.cwd }
    cmd[#cmd + 1] = Config.cli.mux.split.vertical and "--right" or "--bottom"
    local size = Config.cli.mux.split.size
    if size <= 1 then
      vim.list_extend(cmd, { "--percent", tostring(math.max(1, math.min(100, math.floor(size * 100 + 0.5)))) })
    else
      vim.list_extend(cmd, { "--cells", tostring(size) })
    end
    self:add_cmd(cmd)
    self:spawn(cmd)
    Util.info(("Started **%s** in a new WezTerm split"):format(self.tool.name))
  end
end

---@param cmd string[]
function M:spawn(cmd)
  local lines = Util.exec(cmd, { notify = true })
  local pane_id = lines and tonumber(lines[1])
  if not pane_id then
    return
  end
  local pane = M.pane(pane_id) or {
    pane_id = pane_id,
    cwd = self.cwd,
    workspace = self.sid,
  }
  self.id = "wezterm: " .. pane_id
  self.wezterm_pane_id = pane_id
  self.wezterm_tab_id = pane.tab_id
  self.wezterm_window_id = pane.window_id
  self.wezterm_workspace = pane.workspace
  self.mux_session = pane.workspace
  self.started = true
  Util.set_state(state_key(pane_id), { tool = self.tool.name, cwd = self.cwd, workspace = pane.workspace })
end

function M:is_running()
  return self.wezterm_pane_id and M.pane(self.wezterm_pane_id) ~= nil
end

---@param ret string[]
function M:add_cmd(ret)
  if self.tool.env and not vim.tbl_isempty(self.tool.env) then
    ret[#ret + 1] = "env"
    for key, value in pairs(self.tool.env) do
      if value == false then
        vim.list_extend(ret, { "-u", key })
      else
        ret[#ret + 1] = ("%s=%s"):format(key, tostring(value))
      end
    end
  end
  vim.list_extend(ret, self.tool.cmd)
end

---@class sidekick.wezterm.Pane
---@field pane_id integer
---@field tab_id? integer
---@field window_id? integer
---@field workspace? string
---@field cwd? string

---@param opts? { cmd?:string[], notify?:boolean }
---@return sidekick.wezterm.Pane[]
function M.panes(opts)
  opts = opts or {}
  local cmd = opts.cmd or { "wezterm", "cli", "list", "--format", "json" }
  local _, stdout = Util.exec(cmd, { notify = opts.notify == true })
  if not stdout or stdout == "" then
    return {}
  end
  local ok, panes = pcall(vim.json.decode, stdout)
  if not ok or type(panes) ~= "table" then
    if opts.notify then
      Util.error("Failed to decode `wezterm cli list --format json`")
    end
    return {}
  end
  return vim.tbl_map(function(pane)
    return {
      pane_id = assert(tonumber(pane.pane_id), "invalid wezterm pane_id: " .. tostring(pane.pane_id)),
      tab_id = pane.tab_id and tonumber(pane.tab_id) or nil,
      window_id = pane.window_id and tonumber(pane.window_id) or nil,
      workspace = pane.workspace,
      cwd = normalize_cwd(pane.cwd),
    }
  end, panes)
end

---@param pane_id integer
---@return sidekick.wezterm.Pane?
function M.pane(pane_id)
  for _, pane in ipairs(M.panes()) do
    if pane.pane_id == pane_id then
      return pane
    end
  end
end

function M.clients()
  local _, stdout = Util.exec({ "wezterm", "cli", "list-clients", "--format", "json" }, { notify = false })
  if not stdout or stdout == "" then
    return {}
  end
  local ok, clients = pcall(vim.json.decode, stdout)
  if not ok or type(clients) ~= "table" then
    return {}
  end
  local ret = {} ---@type table<integer, integer[]>
  for _, client in ipairs(clients) do
    local pane_id = client.focused_pane_id and tonumber(client.focused_pane_id) or nil
    local pid = client.pid and tonumber(client.pid) or nil
    if pane_id and pid then
      ret[pane_id] = ret[pane_id] or {}
      table.insert(ret[pane_id], pid)
    end
  end
  return ret
end

function M.sessions()
  local ret = {} ---@type sidekick.cli.session.State[]
  local clients = M.clients()
  for _, pane in ipairs(M.panes()) do
    local state = Util.get_state(state_key(pane.pane_id))
    if state then
      ret[#ret + 1] = vim.tbl_extend("force", state_from_pane(pane), {
        cwd = state.cwd or pane.cwd,
        tool = state.tool,
        mux_session = state.workspace or pane.workspace,
        pids = clients[pane.pane_id] or {},
      })
    end
  end
  return ret
end

---@param text string
function M:send(text)
  if self.tool.mux_focus then
    Util.exec({ "wezterm", "cli", "activate-pane", "--pane-id", tostring(self.wezterm_pane_id) }, { notify = false })
  end
  Util.exec({ "wezterm", "cli", "send-text", "--pane-id", tostring(self.wezterm_pane_id) }, { stdin = text })
end

function M:submit()
  Util.exec({ "wezterm", "cli", "send-text", "--pane-id", tostring(self.wezterm_pane_id) }, { stdin = "\n" })
end

function M:dump()
  if not self.wezterm_pane_id then
    return
  end
  local _, ret = Util.exec({
    "wezterm",
    "cli",
    "get-text",
    "--pane-id",
    tostring(self.wezterm_pane_id),
    "--start-line",
    "-999999",
    "--escapes",
  })
  return ret
end

return M
