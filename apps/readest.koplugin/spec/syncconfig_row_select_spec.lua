-- Fork: how SyncConfig:pull picks and applies a server row.
-- A config pull matches the book's file hash OR its metadata hash, so the
-- server can return rows for other copies of the same book: pull must act on
-- the row for THIS file, whose xpointer/page addresses these bytes. The row's
-- position applies only when it was authored more recently than ours.

require("spec_helper")
require("spec.koreader_stubs")

local SyncConfig = require("readest_syncconfig")

-- Paged (PDF-like) document on page `current` of 100.
local function pagedUI(current, drs)
    local values = { readest_sync = drs }
    local ui = {
        document = { info = { has_pages = true }, getPageCount = function() return 100 end },
        doc_settings = {
            readSetting = function(_, k) return values[k] end,
            saveSetting = function(_, k, v) values[k] = v end,
        },
        link = { addCurrentLocationToStack = function() end },
        events = {},
        values = values,
    }
    function ui:getCurrentPage() return current end
    function ui:handleEvent(ev)
        table.insert(self.events, ev)
        if ev.name == "GotoPage" then current = ev.args and ev.args[1] or current end
    end
    return ui
end

local function pullWith(current, rows, opts)
    opts = opts or {}
    local ui = pagedUI(current, opts.drs)
    local respond
    local client = { pullChanges = function(_, _, cb) respond = cb end }
    SyncConfig:pull(ui, { sync_progress_backwards = opts.backwards ~= false }, client,
        "this-file", "meta", opts.interactive or false)
    respond(true, { configs = rows }, 200)
    return ui
end

local function gotoPages(ui)
    local n = 0
    for _, ev in ipairs(ui.events) do
        if ev.name == "GotoPage" then n = n + 1 end
    end
    return n
end

describe("SyncConfig:pull row selection", function()
    it("applies the row for this file even when a sibling copy comes first", function()
        -- Already on this file's synced page 20: choosing the sibling's page 80
        -- would navigate, choosing this file's row does not.
        local ui = pullWith(20, {
            { book_hash = "other-copy", progress = "[80,100]",
              progress_updated_at = "2026-06-30T12:00:00.000Z" },
            { book_hash = "this-file", progress = "[20,100]",
              progress_updated_at = "2026-06-30T11:00:00.000Z" },
        })
        assert.are.equal(0, gotoPages(ui))
    end)

    it("falls back to the first row when none matches this file", function()
        local ui = pullWith(20, {
            { book_hash = "other-copy", progress = "[80,100]",
              progress_updated_at = "2026-06-30T12:00:00.000Z" },
        })
        assert.are.equal(1, gotoPages(ui))
    end)
end)

describe("SyncConfig:pull authored-at rule", function()
    local MINE = 1782817200000 -- 2026-06-30T11:00:00Z

    it("moves back to a position authored later on another device", function()
        local ui = pullWith(50, {
            { book_hash = "this-file", progress = "[30,100]",
              progress_updated_at = "2026-06-30T12:00:00+00:00" },
        }, { drs = { progress_sig = "p:50", progress_updated_at_value = MINE } })
        assert.are.equal(1, gotoPages(ui))
        local drs = ui.values.readest_sync
        assert.are.equal("p:30", drs.progress_sig)
        assert.are.equal(MINE + 3600000, drs.progress_updated_at_value)
    end)

    it("keeps a position authored here more recently, even when the server is ahead", function()
        local ui = pullWith(50, {
            { book_hash = "this-file", progress = "[80,100]",
              progress_updated_at = "2026-06-30T10:00:00+00:00" },
        }, { drs = { progress_sig = "p:50", progress_updated_at_value = MINE } })
        assert.are.equal(0, gotoPages(ui))
        assert.are.equal(MINE, ui.values.readest_sync.progress_updated_at_value)
    end)

    it("only moves forward automatically when backwards sync is off", function()
        local ui = pullWith(50, {
            { book_hash = "this-file", progress = "[30,100]",
              progress_updated_at = "2026-06-30T12:00:00+00:00" },
        }, { backwards = false, drs = { progress_sig = "p:50", progress_updated_at_value = MINE } })
        assert.are.equal(0, gotoPages(ui))
    end)

    it("a manual pull moves back to a newer position even when backwards sync is off", function()
        local ui = pullWith(50, {
            { book_hash = "this-file", progress = "[30,100]",
              progress_updated_at = "2026-06-30T12:00:00+00:00" },
        }, { backwards = false, interactive = true,
             drs = { progress_sig = "p:50", progress_updated_at_value = MINE } })
        assert.are.equal(1, gotoPages(ui))
    end)

    it("adopts the server's time when already at its position (no navigation)", function()
        local ui = pullWith(20, {
            { book_hash = "this-file", progress = "[20,100]",
              progress_updated_at = "2026-06-30T12:00:00Z" },
        })
        assert.are.equal(0, gotoPages(ui))
        local drs = ui.values.readest_sync
        assert.are.equal("p:20", drs.progress_sig)
        assert.are.equal(MINE + 3600000, drs.progress_updated_at_value)
    end)
end)
