std = "lua51"
max_line_length = 140
read_globals = { "import", "_PLUGIN", "WIN_ENV" }

-- The fake SDK defines the globals that Lightroom normally provides.
files["tests/lightroom_sdk.lua"] = {
    allow_defined_top = true,
    globals = { "WIN_ENV" },
    read_globals = { "HOST" },
    unused_args = false,
}
