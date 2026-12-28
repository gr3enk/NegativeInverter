-- Steps per photo:
--   raw --DNG Converter--> uncompressed DNG --neginvert--> positive --DNG Converter--> final DNG
-- The result is saved next to the original, added to the catalog and stacked with it.

local LrApplication = import "LrApplication"
local LrApplicationView = import "LrApplicationView"
local LrBinding = import "LrBinding"
local LrDialogs = import "LrDialogs"
local LrFileUtils = import "LrFileUtils"
local LrFunctionContext = import "LrFunctionContext"
local LrHttp = import "LrHttp"
local LrPathUtils = import "LrPathUtils"
local LrPrefs = import "LrPrefs"
local LrProgressScope = import "LrProgressScope"
local LrTasks = import "LrTasks"
local LrView = import "LrView"

local CONVERTER = WIN_ENV and "C:\\Program Files\\Adobe\\Adobe DNG Converter\\Adobe DNG Converter.exe"
    or "/Applications/Adobe DNG Converter.app/Contents/MacOS/Adobe DNG Converter"
local CONVERTER_URL = "https://helpx.adobe.com/camera-raw/using/adobe-dng-converter.html"
local HELPER = LrPathUtils.child(LrPathUtils.child(_PLUGIN.path, "bin"), WIN_ENV and "neginvert.exe" or "neginvert")
local SUFFIX = "-positive"
local WRITE_OPTIONS = { timeout = 60 }

local DEFAULTS = {
    film = "color",     -- "color" | "bw"
    balance = "single", -- "single" | "roll"
    margin = 10,        -- percent, only used for photos without a crop
    stack = true,
    openDevelop = true,
}

-- Lightroom's codes for rotated photos -> EXIF orientation
local ORIENTATION = { AB = 1, CD = 3, BC = 6, DA = 8 }

local Inverter = {}

local function errorText(err)
    if type(err) == "table" and err.message then return err.message end
    return tostring(err)
end

--------------------------------------------------------------------------------------------------
-- External programs

local function quote(s)
    if WIN_ENV then
        -- File names cannot contain quotes. A trailing backslash would escape the closing quote.
        return '"' .. string.gsub(s, "(\\+)$", "%1%1") .. '"'
    end
    return "'" .. string.gsub(s, "'", "'\\''") .. "'"
end

local function readFile(path)
    return LrFileUtils.exists(path) and LrFileUtils.readFile(path) or ""
end

-- Runs a program. Returns its stdout or raises its error message.
local function run(tmp, what, args)
    local out, err = LrPathUtils.child(tmp, "stdout.txt"), LrPathUtils.child(tmp, "stderr.txt")
    local parts = {}
    for _, arg in ipairs(args) do
        parts[#parts + 1] = quote(tostring(arg))
    end
    local command = table.concat(parts, " ") .. " > " .. quote(out) .. " 2> " .. quote(err)
    if WIN_ENV then
        -- cmd.exe may not wait for programs with a window, such as the converter.
        if args[1] == CONVERTER then command = 'start "" /wait ' .. command end
        -- cmd.exe removes the first and the last quote, hence the additional pair.
        command = '"' .. command .. '"'
    end
    local status = LrTasks.execute(command)
    if status ~= 0 then
        local lines = readFile(err)
        error({ message = what .. " failed: " .. (string.match(lines, "neginvert: ([^\r\n]+)") or ("status " .. tostring(status))) })
    end
    return readFile(out)
end

local function convert(tmp, what, source, folder, name, options)
    local args = { CONVERTER }
    for _, option in ipairs(options) do args[#args + 1] = option end
    for _, arg in ipairs({ "-d", folder, "-o", name, source }) do args[#args + 1] = arg end
    run(tmp, what, args)
    local target = LrPathUtils.child(folder, name)
    if not LrFileUtils.exists(target) then
        error({ message = what .. " failed: Adobe DNG Converter did not create a file" })
    end
    return target
end

--------------------------------------------------------------------------------------------------
-- Preparation

local function readCrop(settings)
    local l, t = settings.CropLeft or 0, settings.CropTop or 0
    local r, b = settings.CropRight or 1, settings.CropBottom or 1
    if l == 0 and t == 0 and r == 1 and b == 1 then return nil end
    return { CropLeft = l, CropTop = t, CropRight = r, CropBottom = b, CropAngle = settings.CropAngle or 0 }
end

-- Area used to measure film base, color and brightness: the crop, or the frame without its margin.
local function analysisArea(crop, margin)
    if not crop then
        local m = margin / 100
        return { m, m, 1 - m, 1 - m }
    end
    local l, r = math.min(crop.CropLeft, crop.CropRight), math.max(crop.CropLeft, crop.CropRight)
    local t, b = math.min(crop.CropTop, crop.CropBottom), math.max(crop.CropTop, crop.CropBottom)
    local dx, dy = (r - l) * 0.03, (b - t) * 0.03
    return { l + dx, t + dy, r - dx, b - dy }
end

local function number(v)
    -- independent of the system's decimal separator
    return (string.gsub(string.format("%.5f", v), ",", "."))
end

local function collectJobs(photos, options)
    local jobs, skipped = {}, {}
    for _, photo in ipairs(photos) do
        local path = photo:getRawMetadata("path")
        local name = LrPathUtils.leafName(path)
        local format = photo:getRawMetadata("fileFormat")
        if format ~= "RAW" and format ~= "DNG" then
            skipped[#skipped + 1] = name .. ": not a raw file"
        elseif string.find(LrPathUtils.removeExtension(name), "%-[Pp]ositive?%-?%d*$") then
            skipped[#skipped + 1] = name .. ": is already a positive"
        elseif not LrFileUtils.exists(path) then
            skipped[#skipped + 1] = name .. ": original file not found"
        else
            local settings = photo:getDevelopSettings()
            local crop = readCrop(settings)
            local args = { "--crop" }
            for _, v in ipairs(analysisArea(crop, options.margin)) do args[#args + 1] = number(v) end
            if options.film == "bw" then args[#args + 1] = "--bw" end
            jobs[#jobs + 1] = {
                photo = photo, path = path, name = name, crop = crop, args = args,
                orientation = ORIENTATION[settings.orientation or ""],
            }
        end
    end
    return jobs, skipped
end

local function targetName(folder, source)
    local base = LrPathUtils.removeExtension(LrPathUtils.leafName(source)) .. SUFFIX
    local name, n = base .. ".dng", 2
    while LrFileUtils.exists(LrPathUtils.child(folder, name)) do
        name, n = base .. "-" .. n .. ".dng", n + 1
    end
    return name
end

--------------------------------------------------------------------------------------------------
-- Inversion

local function rawDng(tmp, job)
    local name = "raw.dng"
    LrFileUtils.delete(LrPathUtils.child(tmp, name)) -- the converter does not overwrite
    return convert(tmp, "Reading the raw file", job.path, tmp, name, { "-u", "-p0" })
end

local function helper(tmp, what, first, job, extra)
    local args = { HELPER }
    for _, list in ipairs({ first, job.args, extra or {} }) do
        for _, arg in ipairs(list) do args[#args + 1] = arg end
    end
    return run(tmp, what, args)
end

local function analyze(tmp, job)
    local values = {}
    for v in string.gmatch(helper(tmp, "Analysis", { "analyze", rawDng(tmp, job) }, job), "[%d%.]+") do
        values[#values + 1] = v
    end
    if #values ~= 9 then error({ message = "Analysis failed" }) end
    return values
end

-- Median of each parameter, so outliers (sunsets, bad exposures) do not count.
local function rollColor(all)
    local result = {}
    for i = 1, 9 do
        local column = {}
        for _, values in ipairs(all) do column[#column + 1] = values[i] end
        table.sort(column, function(a, b) return tonumber(a) < tonumber(b) end)
        result[i] = column[math.floor((#column + 1) / 2)]
    end
    return table.concat(result, ",")
end

local function invert(tmp, job, color)
    local extra = {}
    if color then extra[1], extra[2] = "--color", color end
    if job.orientation then extra[#extra + 1] = "--orientation"; extra[#extra + 1] = job.orientation end
    local source, positive = rawDng(tmp, job), LrPathUtils.child(tmp, "positive.dng")
    helper(tmp, "Inversion", { "invert", source, positive }, job, extra)
    local folder = LrPathUtils.parent(job.path)
    return convert(tmp, "Writing the positive", positive, folder, targetName(folder, job.path), { "-c", "-p1" })
end

--------------------------------------------------------------------------------------------------
-- Catalog

local function write(catalog, fn)
    if catalog:withWriteAccessDo("Invert Negative", fn, WRITE_OPTIONS) ~= "executed" then
        error({ message = "The catalog is currently locked" })
    end
end

local function addToCatalog(catalog, job, path, options, collections, problems)
    local stacked = options.stack and LrTasks.pcall(write, catalog, function()
        catalog:addPhoto(path, job.photo, "above")
    end)
    if not stacked then
        write(catalog, function() catalog:addPhoto(path) end)
    end

    -- Settings are only applied reliably in a second transaction and on a freshly fetched photo.
    local photo = catalog:findPhotoByPath(path)
    if not photo then error({ message = "The positive was not added to the catalog: " .. path }) end
    write(catalog, function()
        local settings = {}
        for k, v in pairs(job.crop or {}) do settings[k] = v end
        if options.film == "bw" then settings.ConvertToGrayscale = true end
        if next(settings) then photo:applyDevelopSettings(settings, "Negative Inverted") end

    end)
    -- Metadata is secondary: a problem here must not report the finished positive as failed.
    local copied, reason = LrTasks.pcall(write, catalog, function()
        for _, key in ipairs({ "title", "caption", "label" }) do
            local value = job.photo:getFormattedMetadata(key)
            if value and value ~= "" then photo:setRawMetadata(key, value) end
        end
        local rating = job.photo:getRawMetadata("rating")
        if rating and rating > 0 then photo:setRawMetadata("rating", rating) end
        for _, keyword in ipairs(job.photo:getRawMetadata("keywords") or {}) do
            photo:addKeyword(keyword)
        end
        for _, collection in ipairs(collections) do collection:addPhotos({ photo }) end
    end)
    if not copied then
        problems[#problems + 1] = job.name .. ": inverted, but metadata is incomplete (" .. errorText(reason) .. ")"
    end
    return photo
end

-- Selected regular collections; the new photos should show up there as well.
local function activeCollections(catalog)
    local result = {}
    for _, source in ipairs(catalog:getActiveSources() or {}) do
        if type(source) == "table" and source:type() == "LrCollection" and not source:isSmartCollection() then
            result[#result + 1] = source
        end
    end
    return result
end

local function showResult(catalog, photos, collections, options)
    if #collections == 0 then
        -- Sources such as "Previous Import" do not show the new files: switch to the folder.
        local folder = false
        for _, source in ipairs(catalog:getActiveSources() or {}) do
            if source == catalog.kAllPhotos or (type(source) == "table" and source:type() == "LrFolder") then
                folder = true
            end
        end
        if not folder then
            local target = catalog:getFolderByPath(LrPathUtils.parent(photos[1]:getRawMetadata("path")))
            if target then catalog:setActiveSources({ target }) end
        end
    end
    catalog:setSelectedPhotos(photos[1], photos)
    if options.openDevelop then LrApplicationView.switchToModule("develop") end
end

--------------------------------------------------------------------------------------------------
-- User interface

local function loadOptions()
    local prefs, options = LrPrefs.prefsForPlugin(), {}
    for key, default in pairs(DEFAULTS) do
        if prefs[key] == nil then options[key] = default else options[key] = prefs[key] end
    end
    return options
end

local function askOptions(context, count)
    local props = LrBinding.makePropertyTable(context)
    for key, value in pairs(loadOptions()) do props[key] = value end
    local savedBalance = props.balance
    if count == 1 then props.balance = "single" end -- nothing to share with a single photo

    local f, bind = LrView.osFactory(), LrView.bind
    local GROUP, LINE, LABEL, OPTION = 18, 8, 10, 16 -- spacing in points

    -- One line of the form: right-aligned label column, then the controls, all vertically centered.
    local function line(label, ...)
        local controls = { spacing = OPTION, place_vertical = 0.5 }
        for _, control in ipairs({ ... }) do
            control.place_vertical = 0.5
            controls[#controls + 1] = control
        end
        return f:row({
            spacing = LABEL,
            f:static_text({ title = label, width = LrView.share("label"), alignment = "right", place_vertical = 0.5 }),
            f:row(controls),
        })
    end
    local function group(...)
        return f:column({ spacing = LINE, ... })
    end

    local contents = f:column({
        bind_to_object = props,
        spacing = GROUP,
        group(
            line("Film:",
                f:radio_button({ title = "Color negative", value = bind("film"), checked_value = "color" }),
                f:radio_button({ title = "Black & white", value = bind("film"), checked_value = "bw" }))
        ),
        group(
            -- A pop-up on purpose: macOS treats all radio buttons of the dialog as one group, so a
            -- second set of radio buttons would deselect the film type.
            line("Color balance:",
                f:popup_menu({
                    value = bind("balance"), enabled = count > 1,
                    items = {
                        { title = "Each photo individually", value = "single" },
                        { title = "Shared across the selection (same roll)", value = "roll" },
                    },
                }))
        ),
        group(
            line("Ignore margin:",
                f:slider({ value = bind("margin"), min = 0, max = 30, integral = true, width = 200 }),
                f:static_text({ title = bind({ key = "margin", transform = function(v) return v .. " %" end }), width_in_chars = 5 })),
            line("",
                f:static_text({
                    title = "Keeps sprocket holes and the film holder out of the measurement.\n"
                        .. "For cropped photos, the crop is used instead.",
                    height_in_lines = 2, size = "small",
                }))
        ),
        group(
            line("When done:",
                f:checkbox({ title = "Stack the positive with the original", value = bind("stack") })),
            line("",
                f:checkbox({ title = "Open in the Develop module", value = bind("openDevelop") }))
        ),
    })
    local answer = LrDialogs.presentModalDialog({
        title = count == 1 and "Invert Negative" or ("Invert " .. count .. " Negatives"),
        contents = contents,
        actionVerb = "Invert",
        cancelVerb = "Cancel",
    })
    if answer ~= "ok" then return nil end

    local prefs = LrPrefs.prefsForPlugin()
    for key in pairs(DEFAULTS) do prefs[key] = props[key] end
    if count == 1 then prefs.balance = savedBalance end -- keep the choice made for whole rolls
    return loadOptions()
end

local function ready()
    if not LrFileUtils.exists(CONVERTER) then
        if LrDialogs.confirm("Adobe DNG Converter is missing",
            "This plug-in uses the free Adobe DNG Converter to read raw files. "
            .. "Please install it and try again.", "Open Download Page", "Cancel") == "ok" then
            LrHttp.openUrlInBrowser(CONVERTER_URL)
        end
        return false
    end
    if not LrFileUtils.exists(HELPER) then
        LrDialogs.message("Negative Inverter", "The helper program is missing. "
            .. "Please download the plug-in again, or build it with scripts/build.sh.", "critical")
        return false
    end
    return true
end

local function process(context, catalog, options)
    local jobs, problems = collectJobs(catalog:getTargetPhotos(), options)
    local collections = activeCollections(catalog)
    local roll = options.balance == "roll" and #jobs > 1

    local tmp = LrFileUtils.chooseUniqueFileName(
        LrPathUtils.child(LrPathUtils.getStandardFilePath("temp"), "NegativeInverter"))
    LrFileUtils.createAllDirectories(tmp)
    context:addCleanupHandler(function() LrFileUtils.delete(tmp) end)

    local progress = LrProgressScope({ title = "Inverting negatives", functionContext = context })
    progress:setCancelable(true)
    local steps, step = #jobs * (roll and 2 or 1), 0
    local function nextStep(caption)
        progress:setPortionComplete(step, steps)
        progress:setCaption(caption)
        step = step + 1
        return not progress:isCanceled()
    end

    local color
    if roll then
        local all = {}
        for _, job in ipairs(jobs) do
            if not nextStep("Analyzing film: " .. job.name) then return end
            local ok, result = LrTasks.pcall(analyze, tmp, job)
            if ok then all[#all + 1] = result end -- the second pass reports errors
        end
        if #all > 0 then color = rollColor(all) end
    end

    local done = {}
    for _, job in ipairs(jobs) do
        if not nextStep(job.name) then break end
        local ok, result = LrTasks.pcall(function()
            return addToCatalog(catalog, job, invert(tmp, job, color), options, collections, problems)
        end)
        if ok then done[#done + 1] = result
        else problems[#problems + 1] = job.name .. ": " .. errorText(result) end
    end
    progress:done()

    if #done > 0 then showResult(catalog, done, collections, options) end
    if #problems > 0 then
        LrDialogs.message(string.format("%d inverted, %d with problems", #done, #problems),
            table.concat(problems, "\n"), "warning")
    end
end

function Inverter.start(withDialog)
    LrFunctionContext.postAsyncTaskWithContext("Invert Negative", function(context)
        LrDialogs.attachErrorDialogToFunctionContext(context)
        if not ready() then return end
        local catalog = LrApplication.activeCatalog()
        local options
        if withDialog then
            options = askOptions(context, #catalog:getTargetPhotos())
            if not options then return end
        else
            options = loadOptions()
        end
        process(context, catalog, options)
    end)
end

return Inverter
