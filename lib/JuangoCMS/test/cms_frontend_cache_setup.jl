# What the frontend cache's tests share (cms_frontend_cache.jl, and the redirects' tests that check what's purged):
# Wagtail's MockBackend and PURGED_URLS (wagtail/contrib/frontend_cache/tests.py), EventIndex's get_cached_paths
# (wagtail/test/testapp/models.py), and the helpers (all named fc_: test files share one process). Included once.
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))

module FcTests
using Juango, JuangoCMS
"Wagtail's PURGED_URLS."
const PURGED_URLS = Set{String}()
"Wagtail's MockBackend: what it purges goes in PURGED_URLS."
struct MockBackend <: JuangoCMS.FrontendCacheBackend
    hostnames::Vector{String}
end
MockBackend(params::AbstractDict) = MockBackend(JuangoCMS.backend_hostnames(JuangoCMS.backend_params(params)))
JuangoCMS.purge(b::MockBackend, url::AbstractString) = (push!(PURGED_URLS, url); nothing)
end # module FcTests

# (Wagtail's EventIndex.get_cached_paths: its archive too)
JuangoCMS.get_cached_paths(p::CT.EventIndex) = ["/", "/past/"]

"Wagtail's WAGTAILFRONTENDCACHE of MockBackend."
const FC_MOCK_SETTINGS = Dict("varnish" => Dict("BACKEND" => FcTests.MockBackend))

"Run `f()` with the frontend cache's app installed (as in Wagtail's test settings) and these settings."
function fc_installed(f; kw...)
    override_settings(; INSTALLED_APPS = vcat(collect(Juango.settings.INSTALLED_APPS), ["cmsfrontendcache"]), kw...) do
        f()
    end
end
"A frontend cache test: the cms fixture, the app installed, `WAGTAILFRONTENDCACHE` (MockBackend's), PURGED_URLS empty."
function fc_block(f; fixture::Bool = true, WAGTAILFRONTENDCACHE = FC_MOCK_SETTINGS, kw...)
    cms_block(; fixture = fixture) do
        fc_installed(; WAGTAILFRONTENDCACHE = WAGTAILFRONTENDCACHE, kw...) do
            empty!(FcTests.PURGED_URLS)
            f()
        end
    end
end

"""
Run `f()` with the backends' requests answered by `respond(method, url, headers, body) -> (status, body)` (Wagtail's mock
urlopen and requests.post); returns the requests, as (method, url, headers, body).
"""
function fc_http(f, respond = (m, u, h, b) -> (200, "{\"success\": true}"))
    calls = Any[]
    old = JuangoCMS.FRONTEND_CACHE_HTTP[]
    JuangoCMS.FRONTEND_CACHE_HTTP[] = function (m, u, h, b)
        push!(calls, (m, u, h, b))
        respond(m, u, h, b)
    end
    try
        f()
    finally
        JuangoCMS.FRONTEND_CACHE_HTTP[] = old
    end
    calls
end

"Run `f()` with the frontend cache's logger kept in memory (Wagtail's assertLogs): its records' messages at `level` or above."
function fc_logs(f; level = "INFO")
    mem = Juango.MemoryHandler()
    conf = Dict("handlers" => Dict("mem" => Dict("class" => mem, "level" => level)),
                "loggers" => Dict("wagtail" => Dict("handlers" => ["mem"], "level" => level, "propagate" => false)),
                "root" => Dict("handlers" => String[], "level" => "WARNING"))
    override_settings(LOGGING = conf) do
        f()
    end
    String[r.message for r in mem.records]
end

const FC_SETUP_DONE = true
