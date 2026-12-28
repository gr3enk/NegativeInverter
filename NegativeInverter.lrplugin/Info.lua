local items = {
    {
        title = "Invert Negative",
        file = "InvertWithDialog.lua",
        enabledWhen = "photosSelected",
    },
    {
        title = "Invert Negative (Last Settings)",
        file = "InvertDirect.lua",
        enabledWhen = "photosSelected",
    },
}

-- The keyboard shortcut is bound to the exact title "Invert Negative", see README.md.
return {
    LrSdkVersion = 10.0,
    LrSdkMinimumVersion = 6.0,
    LrToolkitIdentifier = "local.negativeinverter",
    LrPluginName = "Negative Inverter",

    LrExportMenuItems = items,  -- File > Plug-in Extras (also available in Develop)
    LrLibraryMenuItems = items, -- Library > Plug-in Extras

    -- Placeholder for local use. scripts/package.sh replaces this line with the real version.
    VERSION = { major = 0, minor = 0, revision = 0, display = "0.0.0-DEV" },
}
