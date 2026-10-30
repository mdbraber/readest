-- main_fork_spec.lua
-- Fork behaviour in main.lua: migrating settings from earlier fork versions,
-- and retrying a background pull's token refresh while the route to the
-- server settles after wake.

require("spec_helper")
local stubs = require("spec.koreader_stubs")
local UIManagerStub = stubs.UIManager

local ReadestSync = require("main")
local SyncAuth = require("readest_syncauth")

local function makePlugin()
    local plugin = stubs.makePullPlugin(ReadestSync,
        { auto_sync = true, access_token = "tok", document = {} })
    plugin.settings.refresh_token = "refresh"
    plugin.path = "."
    return plugin
end

describe("ReadestSync background pull refresh retry", function()
    local original, results

    before_each(function()
        stubs.reset()
        original = SyncAuth.withFreshToken
        results = {}
        SyncAuth.withFreshToken = function(_, _, _, cb)
            local r = table.remove(results, 1) or { true }
            cb(r[1], r[2])
        end
    end)

    after_each(function()
        SyncAuth.withFreshToken = original
    end)

    it("pulls straight away once the token is fresh", function()
        local plugin = makePlugin()
        plugin:scheduleBackgroundPull(1)
        UIManagerStub:drain()
        assert.are.equal(3, #plugin.pull_calls)
    end)

    it("retries with a growing delay while the refresh fails at the network level", function()
        local plugin = makePlugin()
        results = { { false, "refresh failed" }, { false, "refresh failed" }, { true } }
        plugin:scheduleBackgroundPull(1)
        UIManagerStub:drain()
        assert.are.equal(0, #plugin.pull_calls)
        assert.are.equal(2, UIManagerStub._scheduled[1].delay)
        UIManagerStub:drain()
        assert.are.equal(4, UIManagerStub._scheduled[1].delay)
        UIManagerStub:drain()
        assert.are.equal(3, #plugin.pull_calls)
        assert.are.equal(0, plugin.refresh_retries)
    end)

    it("gives up after the last retry and lets the pulls report", function()
        local plugin = makePlugin()
        for _ = 1, 7 do table.insert(results, { false, "refresh failed" }) end
        plugin:scheduleBackgroundPull(1)
        for _ = 1, 7 do UIManagerStub:drain() end
        assert.are.equal(3, #plugin.pull_calls)
        assert.are.equal(0, #UIManagerStub._scheduled)
    end)

    it("does not retry a rejected session", function()
        local plugin = makePlugin()
        results = { { false, "session expired" } }
        plugin:scheduleBackgroundPull(1)
        UIManagerStub:drain()
        assert.are.equal(3, #plugin.pull_calls)
        assert.are.equal(0, #UIManagerStub._scheduled)
    end)

    it("leaves offline pulls to the NetworkConnected rerun", function()
        local plugin = makePlugin()
        stubs.NetworkMgr._online = false
        results = { { false, "refresh failed" } }
        plugin:scheduleBackgroundPull(1)
        UIManagerStub:drain()
        assert.are.equal(3, #plugin.pull_calls)
        assert.are.equal(1, #results) -- no refresh attempted
    end)
end)

describe("ReadestSync:migrateForkSettings", function()
    before_each(function() stubs.reset() end)

    local function migrate(settings)
        local plugin = setmetatable({ settings = settings }, { __index = ReadestSync })
        plugin:migrateForkSettings()
        return plugin.settings
    end

    it("moves api_url to api_base_url without the /api suffix", function()
        local s = migrate({ api_url = "https://readest.example.com/api" })
        assert.are.equal("https://readest.example.com", s.api_base_url)
        assert.is_nil(s.api_url)
    end)

    it("renames remote_progress_wins and drops pull_on_resume", function()
        local s = migrate({ api_base_url = "https://x", remote_progress_wins = true, pull_on_resume = true })
        assert.is_true(s.sync_progress_backwards)
        assert.is_nil(s.remote_progress_wins)
        assert.is_nil(s.pull_on_resume)
    end)

    it("keeps a configured server and fills a missing one with Readest's", function()
        assert.are.equal("https://x", migrate({ api_base_url = "https://x" }).api_base_url)
        assert.are.equal("https://web.readest.com", migrate({}).api_base_url)
    end)
end)
