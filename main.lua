--- @since 25.5.28

-- Yazi plugin entrypoint for sending the current selection to a configured
-- remote target via the `sendrecv` CLI.

--- Collects the currently selected file paths from the active pane.
--- Falls back to the hovered item when nothing is explicitly selected.
--- @return string[]
local get_selected_paths = ya.sync(function()
	local function safe_get(fn)
		local ok, value = pcall(fn)
		if ok then
			return value
		end
		return nil
	end

	local function push_path(paths, value)
		if value == nil then
			return
		end
		-- Newer Yazi (26.x) yields File objects from `selected`; older versions yield Urls.
		-- tostring() on a File gives "File: 0x...", so unwrap its `.url` first.
		local url = safe_get(function()
			return value.url
		end)
		paths[#paths + 1] = tostring(url or value)
	end

	local paths = {}
	local active = safe_get(function()
		return cx.active
	end)
	local selected = active and safe_get(function()
		return active.selected
	end)

	if selected then
		for _, url in pairs(selected) do
			push_path(paths, url)
		end
	end

	if #paths == 0 then
		local current = active and safe_get(function()
			return active.current
		end)
		local hovered = current and safe_get(function()
			return current.hovered
		end)
		if hovered then
			local hovered_url = safe_get(function()
				return hovered.url
			end)
			push_path(paths, hovered_url or hovered)
		end
	end

	return paths
end)

--- Displays a Yazi notification with a consistent timeout.
--- @param level string
--- @param title string
--- @param content string
local function notify(level, title, content)
	ya.notify {
		level = level,
		title = title,
		content = content,
		timeout = 5,
	}
end

--- Shell-quotes each argument and joins them into a command-safe string.
--- @param values string[]
--- @return string
local function shell_quote_all(values)
	local quoted = {}
	for _, value in ipairs(values) do
		quoted[#quoted + 1] = ya.quote(value)
	end
	return table.concat(quoted, " ")
end

--- Raises a JSON parsing error with a consistent prefix.
--- @param message string
local function json_error(message)
	error("invalid JSON: " .. message)
end

--- Minimal JSON decoder used to avoid an external runtime dependency.
--- Supports the subset needed for `sendrecv hosts --json`.
--- @param input string
--- @return any
local function decode_json(input)
	local index = 1

	--- Returns the current character without advancing the cursor.
	local function peek()
		return input:sub(index, index)
	end

	--- Returns the current character and advances the cursor.
	local function next_char()
		local ch = input:sub(index, index)
		index = index + 1
		return ch
	end

	--- Skips any insignificant JSON whitespace.
	local function skip_ws()
		while true do
			local ch = peek()
			if ch == "" or not ch:match("%s") then
				return
			end
			index = index + 1
		end
	end

	local parse_value

	--- Parses a JSON string, including escaped characters and unicode escapes.
	local function parse_string()
		if next_char() ~= '"' then
			json_error("expected string")
		end

		local result = {}
		while true do
			local ch = next_char()
			if ch == "" then
				json_error("unterminated string")
			end
			if ch == '"' then
				return table.concat(result)
			end
			if ch ~= "\\" then
				result[#result + 1] = ch
			else
				local esc = next_char()
				if esc == '"' or esc == "\\" or esc == "/" then
					result[#result + 1] = esc
				elseif esc == "b" then
					result[#result + 1] = "\b"
				elseif esc == "f" then
					result[#result + 1] = "\f"
				elseif esc == "n" then
					result[#result + 1] = "\n"
				elseif esc == "r" then
					result[#result + 1] = "\r"
				elseif esc == "t" then
					result[#result + 1] = "\t"
				elseif esc == "u" then
					local hex = input:sub(index, index + 3)
					if #hex ~= 4 or not hex:match("^%x%x%x%x$") then
						json_error("invalid unicode escape")
					end
					index = index + 4
					result[#result + 1] = utf8.char(tonumber(hex, 16))
				else
					json_error("invalid escape sequence")
				end
			end
		end
	end

	--- Parses a JSON number and returns it as a Lua number.
	local function parse_number()
		local start = index
		local ch = peek()
		if ch == "-" then
			index = index + 1
		end
		while peek():match("%d") do
			index = index + 1
		end
		if peek() == "." then
			index = index + 1
			while peek():match("%d") do
				index = index + 1
			end
		end
		ch = peek()
		if ch == "e" or ch == "E" then
			index = index + 1
			ch = peek()
			if ch == "+" or ch == "-" then
				index = index + 1
			end
			while peek():match("%d") do
				index = index + 1
			end
		end
		local value = tonumber(input:sub(start, index - 1))
		if value == nil then
			json_error("invalid number")
		end
		return value
	end

	--- Parses a JSON array into a sequential Lua table.
	local function parse_array()
		if next_char() ~= "[" then
			json_error("expected array")
		end
		skip_ws()
		local result = {}
		if peek() == "]" then
			index = index + 1
			return result
		end
		while true do
			result[#result + 1] = parse_value()
			skip_ws()
			local ch = next_char()
			if ch == "]" then
				return result
			end
			if ch ~= "," then
				json_error("expected ',' or ']'")
			end
			skip_ws()
		end
	end

	--- Parses a JSON object into a keyed Lua table.
	local function parse_object()
		if next_char() ~= "{" then
			json_error("expected object")
		end
		skip_ws()
		local result = {}
		if peek() == "}" then
			index = index + 1
			return result
		end
		while true do
			local key = parse_string()
			skip_ws()
			if next_char() ~= ":" then
				json_error("expected ':'")
			end
			skip_ws()
			result[key] = parse_value()
			skip_ws()
			local ch = next_char()
			if ch == "}" then
				return result
			end
			if ch ~= "," then
				json_error("expected ',' or '}'")
			end
			skip_ws()
		end
	end

	--- Dispatches to the correct parser for the next JSON token.
	function parse_value()
		skip_ws()
		local ch = peek()
		if ch == '"' then
			return parse_string()
		elseif ch == "{" then
			return parse_object()
		elseif ch == "[" then
			return parse_array()
		elseif ch == "-" or ch:match("%d") then
			return parse_number()
		elseif input:sub(index, index + 3) == "true" then
			index = index + 4
			return true
		elseif input:sub(index, index + 4) == "false" then
			index = index + 5
			return false
		elseif input:sub(index, index + 3) == "null" then
			index = index + 4
			return nil
		end
		json_error("unexpected token")
	end

	local value = parse_value()
	skip_ws()
	if index <= #input then
		json_error("trailing content")
	end
	return value
end

--- Loads configured hosts from the `sendrecv` CLI as JSON.
--- @return table[]|nil hosts
--- @return string|nil err
local function load_hosts()
	local output, err = Command("sendrecv")
		:arg { "hosts", "--json" }
		:output()

	if not output then
		return nil, err and tostring(err) or "failed to run `sendrecv hosts --json`"
	end
	if not output.status.success then
		local stderr = output.stderr ~= "" and output.stderr or output.stdout
		return nil, stderr ~= "" and stderr or "`sendrecv hosts --json` failed"
	end

	local ok, parsed = pcall(decode_json, output.stdout)
	if not ok then
		return nil, parsed
	end
	return parsed, nil
end

--- Filters hosts by a case-insensitive substring match across common fields.
--- @param hosts table[]
--- @param query string|nil
--- @return table[]
local function filter_hosts(hosts, query)
	if not query or query == "" then
		return hosts
	end

	local normalized = query:lower()
	local matches = {}
	for _, host in ipairs(hosts) do
		local haystack = table.concat({
			(host.name or ""):lower(),
			(host.ssh_target or ""):lower(),
			(host.remote_dir or ""):lower(),
		}, "\n")
		if haystack:find(normalized, 1, true) then
			matches[#matches + 1] = host
		end
	end
	return matches
end

--- Removes leading and trailing whitespace from a string.
--- @param value string
--- @return string
local function trim(value)
	return (value:gsub("^%s+", ""):gsub("%s+$", ""))
end

--- Formats a host as a single display line.
--- @param host table
--- @return string
local function format_host_line(host)
	return table.concat({
		host.name or "",
		host.ssh_target or "",
		host.remote_dir or "",
	}, "\t")
end

--- Checks whether `fzf` is available on PATH.
--- @return boolean
local function has_fzf()
	local status, err = Command("fzf"):arg("--version"):status()
	return status ~= nil and err == nil and status.success
end

--- Acquires terminal control for interactive external pickers.
--- Supports both `ui.hide()` and `ya.hide()` depending on Yazi version.
--- @return table|nil permit
--- @return string|nil err
local function hide_ui()
	if ui and type(ui.hide) == "function" then
		return ui.hide(), nil
	end
	if ya and type(ya.hide) == "function" then
		return ya.hide(), nil
	end
	return nil, "Your Yazi version does not expose `ui.hide()` or `ya.hide()`."
end

--- Uses `fzf` for host selection when available, providing a live-updating list.
--- @param hosts table[]
--- @return table|nil host
--- @return string|nil err
local function choose_host_with_fzf(hosts)
	local permit, hide_err = hide_ui()
	if not permit then
		return nil, hide_err
	end

	local child, err = Command("fzf")
		:arg({
			"--prompt=sendrecv host> ",
			"--layout=reverse",
			"--height=60%",
			"--border",
			"--delimiter=\t",
			"--with-nth=2,3,4",
			"--nth=2,3,4",
		})
		:stdin(Command.PIPED)
		:stdout(Command.PIPED)
		:stderr(Command.PIPED)
		:spawn()

	if not child then
		permit:drop()
		return nil, err and tostring(err) or "Failed to start fzf."
	end

	local input = {}
	for i, host in ipairs(hosts) do
		input[#input + 1] = string.format("%d\t%s", i, format_host_line(host))
	end

	local write_ok, write_err = child:write_all(table.concat(input, "\n") .. "\n")
	if write_ok then
		write_ok, write_err = child:flush()
	end

	local output, output_err = child:wait_with_output()
	permit:drop()

	if not write_ok then
		return nil, write_err and tostring(write_err) or "Failed to send candidates to fzf."
	end
	if not output then
		return nil, output_err and tostring(output_err) or "Failed to read fzf output."
	end
	if not output.status.success and output.status.code ~= 130 then
		local stderr = trim(output.stderr or "")
		if stderr ~= "" then
			return nil, stderr
		end
		return nil, string.format("fzf exited with code %s.", output.status.code)
	end

	local selected = trim(output.stdout or "")
	if selected == "" then
		return nil, "cancelled"
	end

	local idx = tonumber(selected:match("^(%d+)"))
	if not idx or not hosts[idx] then
		return nil, "Failed to resolve selected host."
	end

	return hosts[idx], nil
end

--- Prompts the user to choose a host.
--- Uses a text filter first, then a compact picker when multiple matches remain.
--- @param hosts table[]
--- @return table|nil host
--- @return string|nil err
local function choose_host(hosts)
	if #hosts == 0 then
		return nil, "No configured hosts found. Run `sendrecv config init` first."
	end
	if #hosts == 1 then
		return hosts[1], nil
	end
	if has_fzf() then
		return choose_host_with_fzf(hosts)
	end

	local value, event = ya.input {
		title = "sendrecv host search:",
		value = "",
		pos = { "center", w = 50 },
	}
	if event == 2 then
		return nil, "cancelled"
	end
	if event ~= 1 then
		return nil, "host search did not complete"
	end

	local matches = filter_hosts(hosts, value or "")
	if #matches == 0 then
		return nil, "No hosts matched your search."
	end
	if #matches == 1 then
		return matches[1], nil
	end
	if #matches > 35 then
		return nil, "Too many matches. Narrow the search and try again."
	end

	local keys = {
		"1", "2", "3", "4", "5", "6", "7", "8", "9",
		"a", "b", "c", "d", "e", "f", "g", "h", "i", "j", "k", "l", "m",
		"n", "o", "p", "q", "r", "s", "t", "u", "v", "w", "x", "y", "z",
	}
	local candidates = {}
	for i, host in ipairs(matches) do
		candidates[#candidates + 1] = {
			on = keys[i],
			desc = string.format("%s  %s  %s", host.name, host.ssh_target, host.remote_dir),
		}
	end

	local idx = ya.which {
		cands = candidates,
		silent = false,
	}
	if not idx then
		return nil, "cancelled"
	end
	return matches[idx], nil
end

--- Launches the send command in Yazi's shell integration.
--- @param host table
--- @param paths string[]
local function launch_send(host, paths)
	local command = string.format(
		"sendrecv send --remote-host %s %s",
		ya.quote(host.name),
		shell_quote_all(paths)
	)
	ya.emit("shell", { command })
end

return {
	--- Main plugin entrypoint invoked by Yazi.
	entry = function()
		local paths = get_selected_paths()
		if #paths == 0 then
			notify("warn", "sendrecv", "No selected or hovered file to send.")
			return
		end

		local hosts, err = load_hosts()
		if not hosts then
			notify("error", "sendrecv", err)
			return
		end

		local host, pick_err = choose_host(hosts)
		if not host then
			if pick_err ~= "cancelled" then
				notify("warn", "sendrecv", pick_err)
			end
			return
		end

		launch_send(host, paths)
	end,
}
