local M = {}

local HTML_ENTITIES = { ["&"] = "&amp;", ["<"] = "&lt;", [">"] = "&gt;", ['"'] = "&quot;" }

--- Escape text for safe interpolation into HTML
---@param text string
---@return string
function M.html_escape(text)
	return (tostring(text):gsub('[&<>"]', HTML_ENTITIES))
end

--- Escape text for interpolation into an AppleScript string literal
---@param text string
---@return string
local function applescript_escape(text)
	return (text:gsub("\\", "\\\\"):gsub('"', '\\"'))
end

function M.copy_link_macos(html_hex, plain_text)
	local cmd = "osascript"
	local args = {
		"-e",
		string.format(
			'set the clipboard to {«class HTML»:«data HTML%s», string:"%s"}',
			html_hex,
			applescript_escape(plain_text)
		),
	}
	vim.loop.spawn(cmd, { args = args }, function(code)
		if code ~= 0 then
			vim.notify("Failed to copy HTML to clipboard", vim.log.levels.ERROR)
		else
			vim.print("PR link copied to clipboard")
		end
	end)
end

function M.copy_link_linux(clipboard_text)
	if vim.fn.executable("xclip") == 1 then
		vim.system({ "xclip", "-selection", "clipboard" }, { stdin = clipboard_text }, function(obj)
			if obj.code == 0 then
				vim.print("PR link copied to clipboard (plain text)")
			else
				vim.notify("Failed to copy PR link to clipboard", vim.log.levels.ERROR)
			end
		end)
	elseif vim.fn.executable("xsel") == 1 then
		vim.system({ "xsel", "--clipboard", "--input" }, { stdin = clipboard_text }, function(obj)
			if obj.code == 0 then
				vim.print("PR link copied to clipboard (plain text)")
			else
				vim.notify("Failed to copy PR link to clipboard", vim.log.levels.ERROR)
			end
		end)
	else
		vim.notify("No clipboard utility found (xclip/xsel)", vim.log.levels.ERROR)
	end
end

function M.copy_link_windows(clipboard_text)
	if vim.fn.executable("powershell") == 1 then
		vim.system({
			"powershell",
			"-NoLogo",
			"-NoProfile",
			"-Command",
			"Set-Clipboard -Value ([Console]::In.ReadToEnd())",
		}, { stdin = clipboard_text }, function(obj)
			if obj.code == 0 then
				vim.print("PR link copied to clipboard (plain text)")
			else
				vim.notify("Failed to copy PR link to clipboard", vim.log.levels.ERROR)
			end
		end)
	else
		vim.notify("Clipboard utility 'powershell' not found", vim.log.levels.ERROR)
	end
end

function M.open_single_line_floating_text_entry(prompt, width, height)
	local buf = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_buf_set_option(buf, "buftype", "prompt")
	vim.fn.prompt_setprompt(buf, prompt)

	-- Get editor dimensions
	local width = width or 40
	local height = height or 1
	local editor_width = vim.o.columns
	local editor_height = vim.o.lines

	-- Calculate centered position
	local row = math.floor((editor_height - height) / 2)
	local col = math.floor((editor_width - width) / 2)

	-- Open floating window in the center
	local win = vim.api.nvim_open_win(buf, true, {
		relative = "editor",
		width = width,
		height = height,
		row = row,
		col = col,
		style = "minimal",
		border = "single",
	})

	-- Start in insert mode
	vim.api.nvim_command("startinsert")

	-- Handle input on <CR>
	vim.fn.prompt_setcallback(buf, function(text)
		print("You typed: " .. text)
		vim.api.nvim_win_close(win, true)
	end)
end

function M.git_root()
	local handle = io.popen("git rev-parse --show-toplevel 2> /dev/null")
	if handle then
		local result = handle:read("*a")
		handle:close()
		result = result:gsub("%s+$", "")
		return result ~= "" and result or nil
	end
	return nil
end

-- Read a file into a table of lines
function M.read_file_lines(path)
	local lines = {}
	local f = io.open(path, "r")
	if not f then
		return nil
	end
	for line in f:lines() do
		table.insert(lines, line)
	end
	f:close()
	return lines
end

function M.spawn_background_task(cmd, success_message, failure_message)
	local handle
	local stdout = vim.loop.new_pipe(false)
	local stderr = vim.loop.new_pipe(false)

	local output = {}
	local errors = {}

	handle = vim.loop.spawn(cmd[1], {
		args = vim.list_slice(cmd, 2),
		stdio = { nil, stdout, stderr },
	}, function(code, _)
		-- Close handles
		stdout:close()
		stderr:close()
		handle:close()

		vim.schedule(function()
			if code == 0 then
				vim.notify(success_message .. ":\n" .. table.concat(output, "\n"))
			else
				vim.notify(failure_message .. ":\n" .. table.concat(errors, "\n"), vim.log.levels.ERROR)
			end
		end)
	end)

	-- Read stdout
	stdout:read_start(function(err, data)
		if err then
			vim.notify(err, vim.log.levels.ERROR)
			return
		end
		if data then
			for line in data:gmatch("[^\r\n]+") do
				table.insert(output, line)
			end
		end
	end)

	-- Read stderr
	stderr:read_start(function(err, data)
		if err then
			vim.notify(err, vim.log.levels.ERROR)
			return
		end
		if data then
			for line in data:gmatch("[^\r\n]+") do
				table.insert(errors, line)
			end
		end
	end)
end

function M.emojify(word)
	if not word:match("^:") then
		word = ":" .. word
	end

	-- Add trailing colon if missing
	if not word:match(":$") then
		word = word .. ":"
	end

	return word
end

--- Wrapper for the pg_cli
---@param command string pg_cli command
---@param selection string selected instance to switch to
---@param db_instance_dir string Directory containing database instances
---@param pg_ctl string Postgres controll binary
local function run_pg_cli_command(command, selection, db_instance_dir, pg_ctl)
    local raw = vim.fn.system({ pg_ctl, command, "-D", db_instance_dir .. selection })

    if vim.v.shell_error ~= 0 then
        vim.notify(
            "Error running '" .. command .. "' on '" .. selection .. "' instance.",
            vim.log.levels.ERROR
        )
        return
    end

    return raw
end

--- Get all the postgres database instances on the users machine
---@param db_instance_dir string Directory containing database instances
---@param pg_ctl string Postgres controll binary
---@return table names Names of the database instances
---@return string running_instance Currently running database instance
function M.get_postgres_instances(db_instance_dir, pg_ctl)
    local dirs = {}
    local running_instance = ""
    local function list_dirs(dir_path)
        local handle = vim.loop.fs_scandir(dir_path)
        if not handle then
            return dirs
        end
        while true do
            local name, type = vim.loop.fs_scandir_next(handle)
            if not name then
                break
            end
            if type == "directory" then
                local raw =
                    vim.fn.system({ pg_ctl, "status", "-D", dir_path .. "/" .. name })
                if raw:match("server is running") then
                    running_instance = name
                else
                    table.insert(dirs, name)
                end
            end
        end
        return dirs
    end

    return list_dirs(db_instance_dir), running_instance
end

--- Switch postgres instance
---@param selection string selected instance to switch to
---@param db_instance_dir string Directory containing database instances
---@param pg_ctl string Postgres controll binary
function M.switch_postgres_instance(selection, db_instance_dir, pg_ctl)
    local utils = require("pr-tools.utils")
    local _, running_instance = utils.get_postgres_instances(db_instance_dir, pg_ctl)
	if selection == "" or selection == nil then
		return
	end

    local prompt = "Started '" .. selection .. "' instance"

    if db_instance_dir:sub(-1) ~= "/" then
        db_instance_dir = db_instance_dir .. "/"
    end

    if running_instance ~= "" then
        run_pg_cli_command("stop", running_instance, db_instance_dir, pg_ctl)
        prompt = "Switched from '" .. running_instance .. "' to '" .. selection .. "'"
    end

    run_pg_cli_command("start", selection, db_instance_dir, pg_ctl)
    vim.notify(prompt, vim.log.levels.INFO)
end

---@param line string
---@param col integer -- 0-based column index (from nvim_win_get_cursor)
---@return string|nil -- content between quotes under cursor, if any
function M.get_word_under_curser_between_quotes(line, col)
	local found = nil
	for start_idx, quote, content in line:gmatch("()(['\"])(.-)%2") do
		local end_idx = start_idx + #quote + #content + #quote - 1
		if col + 1 >= start_idx and col + 1 <= end_idx then
			found = content
			break
		end
	end
	return found
end

---@param search_dir string -- Directory to search in
---@param word_in_quotes string -- Literal string to search for
---@return string|nil -- ripgrep output, or nil if the command failed
function M.ripgrep_string_in_dir(search_dir, word_in_quotes)
	local handle = io.popen(string.format("rg --vimgrep '%s' %s", word_in_quotes, search_dir))
	local result = handle:read("*a")
	handle:close()
	return result
end

---@class StringMatch
---@field filename string
---@field line integer
---@field col integer

---@param result string -- ripgrep --vimgrep output
---@return StringMatch[]
function M.get_all_string_matches_in_file(result)
	local matches = {}
	for filename, line_num, col_num in result:gmatch("([^:]+):(%d+):(%d+):") do
		table.insert(matches, {
			filename = filename,
			line = tonumber(line_num),
			col = tonumber(col_num),
		})
	end
	return matches
end

---@class StringMatch
---@field filename string
---@field line integer
---@field col integer

---@param cur_file string
---@param row integer -- 1-based row (from nvim_win_get_cursor)
---@param matches StringMatch[]
---@return StringMatch
function M.get_closest_string_match(cur_file, row, matches)
	local function distance(m)
		if cur_file == m.filename then
			return math.abs(row - m.line)
		else
			return math.huge -- other files are less preferred
		end
	end

	-- Find the closest match
	table.sort(matches, function(a, b)
		return distance(a) < distance(b)
	end)

	return matches[1]
end




return M
