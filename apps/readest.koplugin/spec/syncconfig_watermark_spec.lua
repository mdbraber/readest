-- Fork: readest_syncconfig.lua's progress watermark (progress_sig +
-- progress_updated_at_value = "the position we're synced to and when it was
-- authored"). It advances on a real local move (push side) and on adopting a
-- server position (pull side), mirroring the app's progressWatermark.
-- progressUpdatedAt must only advance to "now" on a genuine move so an idle
-- device cannot clobber a newer position from another device.

local spec_helper = require("spec_helper")

-- KOReader modules pulled at require-time by readest_syncconfig.
-- These stubs replace modules other spec files load from koreader_stubs /
-- spec_helper. busted runs every spec file in one Lua state, so save the
-- originals here and restore them in the file-level teardown below.
local STUBBED_MODULES = { "ui/event", "ui/widget/infomessage", "ui/uimanager", "util", "ffi/sha2", "readest_i18n", "readest_syncconfig" }
local saved_preload, saved_loaded = {}, {}
for _, name in ipairs(STUBBED_MODULES) do
    saved_preload[name] = package.preload[name]
    saved_loaded[name] = package.loaded[name]
    package.loaded[name] = nil
end
teardown(function()
    for _, name in ipairs(STUBBED_MODULES) do
        package.preload[name] = saved_preload[name]
        package.loaded[name] = saved_loaded[name]
    end
end)

package.preload["ui/event"] = function()
    return { new = function() return {} end }
end
package.preload["ui/widget/infomessage"] = function()
    return { new = function() return {} end }
end
package.preload["ui/uimanager"] = function()
    return { show = function() end }
end
package.preload["util"] = function()
    return {}
end
package.preload["ffi/sha2"] = function()
    return { md5 = function() return "hash" end }
end
package.preload["readest_i18n"] = function()
    return function(s) return s end
end

describe("readest_syncconfig progress watermark", function()
    local SyncConfig
    local NOW = 1782820800000 -- 2026-06-30T12:00:00Z
    local HOUR = 3600000

    before_each(function()
        spec_helper.reset()
        package.loaded["readest_syncconfig"] = nil
        SyncConfig = require("readest_syncconfig")
    end)

    describe("toMs", function()
        it("parses the server's timestamptz forms and passes numbers through", function()
            assert.are.equal(NOW, SyncConfig:toMs("2026-06-30T12:00:00Z"))
            assert.are.equal(NOW, SyncConfig:toMs("2026-06-30T12:00:00.000Z"))
            assert.are.equal(NOW + 123, SyncConfig:toMs("2026-06-30T12:00:00.123+00:00"))
            assert.are.equal(NOW, SyncConfig:toMs("2026-06-30T14:00:00+02:00"))
            assert.are.equal(NOW, SyncConfig:toMs(NOW))
            assert.are.equal(0, SyncConfig:toMs("1970-01-01T00:00:00Z"))
            assert.is_nil(SyncConfig:toMs(nil))
        end)
    end)

    describe("resolveProgressUpdatedAt", function()
        it("claims nothing (0) for the first position it ever sees", function()
            local drs = {}
            assert.are.equal(0, SyncConfig:resolveProgressUpdatedAt(drs, "p:3", NOW))
            assert.are.equal("p:3", drs.progress_sig)
            -- Still unmoved: still no claim.
            assert.are.equal(0, SyncConfig:resolveProgressUpdatedAt(drs, "p:3", NOW))
        end)

        it("claims nothing for the seeded open position, then authors a real move", function()
            local drs = {}
            assert.is_true(SyncConfig:seedPosition(drs, "p:3"))
            assert.are.equal(0, SyncConfig:resolveProgressUpdatedAt(drs, "p:3", NOW))
            assert.are.equal(NOW, SyncConfig:resolveProgressUpdatedAt(drs, "p:4", NOW))
        end)

        it("does not reseed over an existing watermark", function()
            local drs = { progress_sig = "p:5", progress_updated_at_value = NOW - HOUR }
            assert.is_false(SyncConfig:seedPosition(drs, "p:9"))
            assert.are.equal("p:5", drs.progress_sig)
        end)

        it("carries the watermark when the position is unchanged", function()
            local drs = { progress_sig = "p:5", progress_updated_at_value = NOW - HOUR }
            assert.are.equal(NOW - HOUR, SyncConfig:resolveProgressUpdatedAt(drs, "p:5", NOW))
        end)

        it("reads an ISO watermark written by an older plugin version", function()
            local drs = { progress_sig = "p:5", progress_updated_at_value = "2026-06-30T11:00:00.000Z" }
            assert.are.equal(NOW - HOUR, SyncConfig:resolveProgressUpdatedAt(drs, "p:5", NOW))
        end)

        it("authors 'now' on a real move to a new position", function()
            local drs = { progress_sig = "p:5", progress_updated_at_value = NOW - HOUR }
            assert.are.equal(NOW, SyncConfig:resolveProgressUpdatedAt(drs, "p:6", NOW))
            assert.are.equal("p:6", drs.progress_sig)
        end)
    end)

    describe("isServerNewer", function()
        it("lets the server win when we have no claim", function()
            assert.is_true(SyncConfig:isServerNewer(nil, NOW))
        end)
        it("is true when the server position was authored later", function()
            assert.is_true(SyncConfig:isServerNewer(NOW - HOUR, NOW))
        end)
        it("is false when ours is the same or newer", function()
            assert.is_false(SyncConfig:isServerNewer(NOW, NOW))
            assert.is_false(SyncConfig:isServerNewer(NOW + HOUR, NOW))
        end)
    end)

    describe("syncedAuthoredAt", function()
        it("returns the watermark value when it matches the current position", function()
            local drs = { progress_sig = "p:7", progress_updated_at_value = NOW }
            assert.are.equal(NOW, SyncConfig:syncedAuthoredAt(drs, "p:7", NOW))
        end)
        it("returns nil when the watermark is for a different position", function()
            local drs = { progress_sig = "p:7", progress_updated_at_value = NOW }
            assert.is_nil(SyncConfig:syncedAuthoredAt(drs, "p:8", NOW))
        end)
        it("returns nil for a seeded position nobody authored here", function()
            local drs = {}
            SyncConfig:seedPosition(drs, "p:7")
            assert.is_nil(SyncConfig:syncedAuthoredAt(drs, "p:7", NOW))
        end)
    end)

    describe("scenarios", function()
        it("an unmoved device inherits the server's authored-at (no clobber)", function()
            -- Open at page 1 with no prior watermark: the server (page 1 @ T0)
            -- wins the decision, we're already there, so we adopt its time.
            local drs = {}
            local t0 = NOW - 4 * HOUR
            assert.is_true(SyncConfig:isServerNewer(SyncConfig:syncedAuthoredAt(drs, "p:1", NOW), t0))
            SyncConfig:setSyncedPosition(drs, "p:1", t0, NOW)
            -- Hours later we still haven't moved and push on close: T0, not now.
            assert.are.equal(t0, SyncConfig:resolveProgressUpdatedAt(drs, "p:1", NOW + 2 * HOUR))
        end)

        it("after adopting a newer server position, a later push inherits its time", function()
            local drs = { progress_sig = "p:1", progress_updated_at_value = NOW - 10 * HOUR }
            local server_prog = NOW - HOUR
            assert.is_true(SyncConfig:isServerNewer(
                SyncConfig:syncedAuthoredAt(drs, "p:1", NOW), server_prog))
            SyncConfig:setSyncedPosition(drs, "p:10", server_prog, NOW)
            assert.are.equal(server_prog, SyncConfig:resolveProgressUpdatedAt(drs, "p:10", NOW + HOUR))
            -- A genuine move past it authors 'now'.
            assert.are.equal(NOW + HOUR, SyncConfig:resolveProgressUpdatedAt(drs, "p:11", NOW + HOUR))
        end)

        it("keeps the adopted time where the view settles inside the window", function()
            -- Crengine reports the page-top xpointer, not the one we jumped to.
            local drs = {}
            local server_prog = NOW - HOUR
            SyncConfig:setSyncedPosition(drs, "x:/body/p[3]/text().5", server_prog, NOW)
            assert.are.equal(server_prog,
                SyncConfig:resolveProgressUpdatedAt(drs, "x:/body/p[3]/text().0", NOW + 2000))
            -- The window is spent: the next move is ours.
            assert.are.equal(NOW + 9000,
                SyncConfig:resolveProgressUpdatedAt(drs, "x:/body/p[4]/text().0", NOW + 9000))
        end)

        it("authors 'now' for a move after the adoption window", function()
            local drs = {}
            SyncConfig:setSyncedPosition(drs, "p:10", NOW - HOUR, NOW)
            assert.are.equal(NOW + 60000, SyncConfig:resolveProgressUpdatedAt(drs, "p:11", NOW + 60000))
        end)

        it("does not re-adopt the server position once synced (no churn)", function()
            local drs = { progress_sig = "p:10", progress_updated_at_value = NOW }
            assert.is_false(SyncConfig:isServerNewer(SyncConfig:syncedAuthoredAt(drs, "p:10", NOW), NOW))
        end)
    end)
end)
