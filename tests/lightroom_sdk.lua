-- Fake of the Lightroom SDK, just large enough to run the plug-in outside of Lightroom.
-- The Python side provides HOST with file system and process functions.

package.path = HOST.plugin .. "/?.lua"
_PLUGIN = { path = HOST.plugin }
WIN_ENV = HOST.windows or nil

SDK = { target = {}, prefs = {}, sources = {} }

function SDK.reset()
    SDK.messages, SDK.added, SDK.steps = {}, {}, {}
    SDK.radio, SDK.module, SDK.activeFolder, SDK.selected = {}, nil, nil, nil
end

local writing = false

function SDK.photo(path, format, develop, metadata)
    local photo = { path = path, metadata = metadata or {}, applied = {}, written = {}, keywords = {} }
    function photo:getRawMetadata(key)
        if key == "path" then return path end
        if key == "fileFormat" then return format end
        return self.metadata[key]
    end
    function photo:getFormattedMetadata(key) return self.metadata[key] or "" end
    function photo:getDevelopSettings() return develop or {} end
    function photo:applyDevelopSettings(settings)
        assert(writing, "write access required")
        for key, value in pairs(settings) do self.applied[key] = value end
    end
    function photo:setRawMetadata(key, value)
        assert(writing, "write access required")
        self.written[key] = value
    end
    function photo:addKeyword(keyword)
        assert(writing, "write access required")
        self.keywords[#self.keywords + 1] = keyword
    end
    return photo
end

local catalog = { kAllPhotos = {} }

function catalog:withWriteAccessDo(name, fn)
    assert(not writing, "nested write access")
    writing = true
    local ok, err = pcall(fn)
    writing = false
    if not ok then error(err, 0) end
    return "executed"
end

function catalog:addPhoto(path, stackWith)
    assert(writing, "write access required")
    assert(HOST.exists(path), "file does not exist: " .. path)
    if stackWith and stackWith.metadata.failStack then error("cannot stack") end
    local photo = SDK.photo(path, "DNG")
    photo.stackedWith = stackWith
    SDK.added[#SDK.added + 1] = photo
    return photo
end

function catalog:findPhotoByPath(path)
    for _, photo in ipairs(SDK.added) do
        if photo.path == path then return photo end
    end
end

function catalog:getTargetPhotos() return SDK.target end
function catalog:getActiveSources() return SDK.sources end
function catalog:getFolderByPath(path) return { path = path } end
function catalog:setActiveSources(sources) SDK.activeFolder = sources[1].path end
function catalog:setSelectedPhotos(active, photos) SDK.selected = #photos end

local viewFactory = setmetatable({}, {
    __index = function(_, kind)
        return function(_, args)
            if kind == "radio_button" then SDK.radio[args.value] = true end
            return args
        end
    end,
})

local modules = {
    LrApplication = { activeCatalog = function() return catalog end },
    LrApplicationView = { switchToModule = function(name) SDK.module = name end },
    LrBinding = { makePropertyTable = function() return {} end },
    LrDialogs = {
        attachErrorDialogToFunctionContext = function() end,
        message = function(title, text) SDK.messages[#SDK.messages + 1] = title .. "\n" .. (text or "") end,
        confirm = function(title) SDK.messages[#SDK.messages + 1] = title; return "cancel" end,
        presentModalDialog = function() return SDK.answer or "ok" end,
    },
    LrFileUtils = {
        exists = HOST.exists,
        readFile = HOST.read,
        delete = HOST.delete,
        createAllDirectories = HOST.mkdirs,
        chooseUniqueFileName = function(path) return path end,
    },
    LrFunctionContext = {
        postAsyncTaskWithContext = function(_, fn)
            local handlers = {}
            fn({ addCleanupHandler = function(_, handler) handlers[#handlers + 1] = handler end })
            for _, handler in ipairs(handlers) do handler() end
        end,
    },
    LrHttp = {},
    LrPathUtils = {
        child = function(folder, name) return folder .. HOST.separator .. name end,
        leafName = function(path) return (path:match("[^/\\]+$")) end,
        parent = function(path) return (path:match("^(.*)[/\\][^/\\]+$")) end,
        removeExtension = function(path) return (path:gsub("%.[^./\\]+$", "")) end,
        getStandardFilePath = function() return HOST.temp end,
    },
    LrPrefs = { prefsForPlugin = function() return SDK.prefs end },
    LrProgressScope = function()
        return {
            setCancelable = function() end,
            setPortionComplete = function(_, done, total) SDK.steps[#SDK.steps + 1] = done .. "/" .. total end,
            setCaption = function() end,
            isCanceled = function() return false end,
            done = function() end,
        }
    end,
    LrTasks = { execute = HOST.execute, pcall = pcall },
    LrView = {
        osFactory = function() return viewFactory end,
        bind = function(key) return key end,
        share = function(name) return name end,
    },
}

function import(name)
    return assert(modules[name], "SDK module not faked: " .. name)
end
