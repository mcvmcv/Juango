# The frontend cache (src/frontend_cache/, the "cmsfrontendcache" app), with Wagtail's
# wagtail/contrib/frontend_cache/tests.py ported: its test classes are the testsets, their test methods comments. The
# backends' requests are answered by fc_http, as Wagtail mocks urlopen, requests.post, boto3's _create_invalidation
# and Azure's _make_purge_call (here the requests themselves are checked). Left out, each noted where it would be: the
# Azure SDK version deprecation warnings (no SDK). The redirects' purges are checked in cms_redirects.jl and
# cms_redirects_admin.jl.
# julia --project=test lib/JuangoCMS/test/cms_frontend_cache.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))
@isdefined(FC_SETUP_DONE) || include(joinpath(@__DIR__, "cms_frontend_cache_setup.jl"))

const FC_EVENTPAGE_URLS = Set(["http://localhost/events/final-event/", "http://localhost/events/christmas/",
                               "http://localhost/events/saint-patrick/", "http://localhost/events/tentative-unpublished-event/",
                               "http://localhost/events/someone-elses-event/", "http://localhost/secret-plans/steal-underpants/"])
const FC_PURGED = FcTests.PURGED_URLS
"The paths a CloudFront invalidation request names."
fc_invalidation_paths(body) = String[m[1] for m in eachmatch(r"<Path>(.*?)</Path>", body)]
fc_varnish() = Dict("varnish" => Dict("BACKEND" => "wagtail.contrib.frontend_cache.backends.HTTPBackend", "LOCATION" => "http://localhost:8000"))
fc_cloudfront() = Dict("cloudfront" => Dict("BACKEND" => "wagtail.contrib.frontend_cache.backends.CloudfrontBackend", "DISTRIBUTION_ID" => "frontend",
                                            "AWS_ACCESS_KEY_ID" => "test-access-key", "AWS_SECRET_ACCESS_KEY" => "test-secret-key"))

"Wagtail's _test_http_with_side_effect: a purge through the HTTP backend, its request answered by `respond`."
function fc_test_http(respond)
    backends = get_backends(; backend_settings = fc_varnish())
    @test Set(keys(backends)) == Set(["varnish"])
    @test backends["varnish"] isa HTTPBackend
    calls = fc_http(respond) do
        JuangoCMS.purge(backends["varnish"], "http://www.wagtail.org/home/events/christmas/")
    end
    @test length(calls) == 1
    method, url, headers, _ = calls[1]
    @test method == "PURGE"
    @test url == "http://localhost:8000/home/events/christmas/"
    @test ("Host" => "www.wagtail.org") in headers
end
"Wagtail's TestCloudflarePurgeBatchSize.get_backend."
fc_cloudflare(; extra...) = CloudflareBackend(Dict{String,Any}("ZONEID" => "zone", "BEARER_TOKEN" => "token", (string(k) => v for (k, v) in extra)...))
"Wagtail's get_purged_chunks: the URLs of each request to Cloudflare."
fc_chunks(calls) = [Juango.JSON.parse(c[4])["files"] for c in calls]

@testset "TestBackendConfiguration" begin
    # test_default
    @test length(get_backends()) == 0

    # test_varnish
    backends = get_backends(; backend_settings = fc_varnish())
    @test Set(keys(backends)) == Set(["varnish"])
    @test backends["varnish"] isa HTTPBackend
    @test backends["varnish"].cache_scheme == "http"
    @test backends["varnish"].cache_netloc == "localhost:8000"

    # test_cloudflare
    backends = get_backends(; backend_settings = Dict("cloudflare" => Dict(
        "BACKEND" => "wagtail.contrib.frontend_cache.backends.CloudflareBackend", "EMAIL" => "test@test.com",
        "API_KEY" => "this is the api key", "ZONEID" => "this is a zone id", "BEARER_TOKEN" => "this is a bearer token")))
    @test Set(keys(backends)) == Set(["cloudflare"])
    @test backends["cloudflare"] isa CloudflareBackend
    @test backends["cloudflare"].cloudflare_email == "test@test.com"
    @test backends["cloudflare"].cloudflare_api_key == "this is the api key"
    @test backends["cloudflare"].cloudflare_token == "this is a bearer token"

    # test_cloudfront
    backends = get_backends(; backend_settings = Dict("cloudfront" => Dict(
        "BACKEND" => "wagtail.contrib.frontend_cache.backends.CloudfrontBackend", "DISTRIBUTION_ID" => "frontend",
        "AWS_ACCESS_KEY_ID" => "my-access-key-id", "AWS_SECRET_ACCESS_KEY" => "my-secret-access-key")))
    @test Set(keys(backends)) == Set(["cloudfront"])
    @test backends["cloudfront"] isa CloudfrontBackend
    @test backends["cloudfront"].cloudfront_distribution_id == "frontend"
    credentials = backends["cloudfront"].credentials
    @test credentials.method == "explicit"
    @test credentials.access_key == "my-access-key-id"
    @test credentials.secret_key == "my-secret-access-key"

    # test_azure_cdn
    backends = get_backends(; backend_settings = Dict("azure_cdn" => Dict(
        "BACKEND" => "wagtail.contrib.frontend_cache.backends.AzureCdnBackend", "RESOURCE_GROUP_NAME" => "test-resource-group",
        "CDN_PROFILE_NAME" => "wagtail-io-profile", "CDN_ENDPOINT_NAME" => "wagtail-io-endpoint")))
    @test Set(keys(backends)) == Set(["azure_cdn"])
    @test backends["azure_cdn"] isa AzureCdnBackend
    @test backends["azure_cdn"].resource_group_name == "test-resource-group"
    @test backends["azure_cdn"].cdn_profile_name == "wagtail-io-profile"
    @test backends["azure_cdn"].cdn_endpoint_name == "wagtail-io-endpoint"

    # test_azure_cdn_deprecation: left out (the azure-mgmt-cdn version: no SDK)

    # test_azure_front_door
    backends = get_backends(; backend_settings = Dict("azure_front_door" => Dict(
        "BACKEND" => "wagtail.contrib.frontend_cache.backends.AzureFrontDoorBackend", "RESOURCE_GROUP_NAME" => "test-resource-group",
        "FRONT_DOOR_NAME" => "wagtail-io-front-door")))
    @test Set(keys(backends)) == Set(["azure_front_door"])
    @test backends["azure_front_door"] isa AzureFrontDoorBackend
    @test backends["azure_front_door"].resource_group_name == "test-resource-group"
    @test backends["azure_front_door"].front_door_name == "wagtail-io-front-door"

    # test_azure_front_door_deprecation: left out (the azure-mgmt-frontdoor version: no SDK)

    # test_azure_cdn_get_client
    mock_credentials = () -> "a token"
    backends = get_backends(; backend_settings = Dict("azure_cdn" => Dict(
        "BACKEND" => "wagtail.contrib.frontend_cache.backends.AzureCdnBackend", "RESOURCE_GROUP_NAME" => "test-resource-group",
        "CDN_PROFILE_NAME" => "wagtail-io-profile", "CDN_ENDPOINT_NAME" => "wagtail-io-endpoint",
        "SUBSCRIPTION_ID" => "fake-subscription-id", "CREDENTIALS" => mock_credentials)))
    @test Set(keys(backends)) == Set(["azure_cdn"])
    client = JuangoCMS.azure_client(backends["azure_cdn"])
    @test client isa JuangoCMS.AzureManagementClient && client.kind === :cdn
    @test client.subscription_id == "fake-subscription-id"
    @test client.credential === mock_credentials

    # test_azure_front_door_get_client
    backends = get_backends(; backend_settings = Dict("azure_front_door" => Dict(
        "BACKEND" => "wagtail.contrib.frontend_cache.backends.AzureFrontDoorBackend", "RESOURCE_GROUP_NAME" => "test-resource-group",
        "FRONT_DOOR_NAME" => "wagtail-io-fake-front-door-name", "SUBSCRIPTION_ID" => "fake-subscription-id", "CREDENTIALS" => mock_credentials)))
    client = JuangoCMS.azure_client(backends["azure_front_door"])
    @test Set(keys(backends)) == Set(["azure_front_door"])
    @test client isa JuangoCMS.AzureManagementClient && client.kind === :frontdoor
    @test client.subscription_id == "fake-subscription-id"
    @test client.credential === mock_credentials

    # test_azure_cdn_purge (Wagtail mocks _make_purge_call: here its request)
    backends = get_backends(; backend_settings = Dict("azure_cdn" => Dict(
        "BACKEND" => "wagtail.contrib.frontend_cache.backends.AzureCdnBackend", "RESOURCE_GROUP_NAME" => "test-resource-group",
        "CDN_PROFILE_NAME" => "wagtail-io-profile", "CDN_ENDPOINT_NAME" => "wagtail-io-endpoint",
        "CREDENTIALS" => "Fake credentials", "SUBSCRIPTION_ID" => "fake-subscription-id")))
    @test Set(keys(backends)) == Set(["azure_cdn"])
    @test backends["azure_cdn"] isa AzureCdnBackend
    calls = fc_http((m, u, h, b) -> (202, "")) do
        JuangoCMS.purge(backends["azure_cdn"], "http://www.wagtail.org/home/events/christmas/?test=1")
    end
    @test length(calls) == 1
    m, u, h, b = calls[1]
    @test m == "POST" && startswith(u, "https://management.azure.com/subscriptions/fake-subscription-id/resourceGroups/test-resource-group/providers/Microsoft.Cdn/profiles/wagtail-io-profile/endpoints/wagtail-io-endpoint/purge?")
    @test ("Authorization" => "Bearer Fake credentials") in h
    @test Juango.JSON.parse(b)["contentPaths"] == ["/home/events/christmas/?test=1"]
    calls = fc_http((m, u, h, b) -> (202, "")) do
        JuangoCMS.purge_batch(backends["azure_cdn"], ["http://www.wagtail.org/home/events/christmas/?test=1", "http://torchbox.com/blog/"])
    end
    @test length(calls) == 1
    @test Juango.JSON.parse(calls[1][4])["contentPaths"] == ["/home/events/christmas/?test=1", "/blog/"]

    # test_azure_front_door_purge
    backends = get_backends(; backend_settings = Dict("azure_front_door" => Dict(
        "BACKEND" => "wagtail.contrib.frontend_cache.backends.AzureFrontDoorBackend", "RESOURCE_GROUP_NAME" => "test-resource-group",
        "FRONT_DOOR_NAME" => "wagtail-io-front-door", "CREDENTIALS" => "Fake credentials", "SUBSCRIPTION_ID" => "fake-subscription-id")))
    @test Set(keys(backends)) == Set(["azure_front_door"])
    @test backends["azure_front_door"] isa AzureFrontDoorBackend
    calls = fc_http((m, u, h, b) -> (202, "")) do
        JuangoCMS.purge(backends["azure_front_door"], "http://www.wagtail.org/home/events/christmas/?test=1")
    end
    @test length(calls) == 1
    @test startswith(calls[1][2], "https://management.azure.com/subscriptions/fake-subscription-id/resourceGroups/test-resource-group/providers/Microsoft.Network/frontDoors/wagtail-io-front-door/purge?")
    @test Juango.JSON.parse(calls[1][4])["contentPaths"] == ["/home/events/christmas/?test=1"]
    calls = fc_http((m, u, h, b) -> (202, "")) do
        JuangoCMS.purge_batch(backends["azure_front_door"], ["http://www.wagtail.org/home/events/christmas/?test=1", "http://torchbox.com/blog/"])
    end
    @test length(calls) == 1
    @test Juango.JSON.parse(calls[1][4])["contentPaths"] == ["/home/events/christmas/?test=1", "/blog/"]
    # (an error answer is logged, not raised)
    logs = fc_logs(; level = "ERROR") do
        fc_http((m, u, h, b) -> (403, "denied")) do
            JuangoCMS.purge(backends["azure_front_door"], "http://www.wagtail.org/blog/")
        end
    end
    @test length(logs) == 1 && occursin("Couldn't purge '/blog/' from AzureFrontDoorBackend cache.", logs[1])

    # test_http, test_http_httperror, test_http_urlerror (_test_http_with_side_effect)
    @test isempty(fc_logs(; level = "ERROR") do
        fc_test_http((m, u, h, b) -> (200, ""))
    end)
    logs = fc_logs(; level = "ERROR") do
        fc_test_http((m, u, h, b) -> (500, ""))
    end
    @test occursin("Couldn't purge 'http://www.wagtail.org/home/events/christmas/' from HTTP cache. HTTPError: 500 Internal Server Error", logs[1])
    logs = fc_logs(; level = "ERROR") do
        fc_test_http((m, u, h, b) -> throw(ErrorException("just for tests")))
    end
    @test occursin("Couldn't purge 'http://www.wagtail.org/home/events/christmas/' from HTTP cache. URLError: just for tests", logs[1])

    # test_cloudfront_validate_distribution_id
    @test_throws Juango.ImproperlyConfigured get_backends(; backend_settings = Dict("cloudfront" => Dict("BACKEND" => "wagtail.contrib.frontend_cache.backends.CloudfrontBackend")))

    # test_cloudfront_purge_with_query_string (Wagtail mocks _create_invalidation: here its signed request)
    backends = get_backends(; backend_settings = fc_cloudfront())
    calls = fc_http((m, u, h, b) -> (201, "")) do
        JuangoCMS.purge(backends["cloudfront"], "http://www.example.com/path/to/page?query=value&another=param")
    end
    @test length(calls) == 1
    @test calls[1][2] == "https://cloudfront.amazonaws.com/2020-05-31/distribution/frontend/invalidation"
    @test fc_invalidation_paths(calls[1][4]) == ["/path/to/page?query=value&amp;another=param"]
    auth = Dict(calls[1][3])["Authorization"]
    @test startswith(auth, "AWS4-HMAC-SHA256 Credential=test-access-key/") && occursin("/us-east-1/cloudfront/aws4_request", auth)

    # test_cloudfront_purge_root_with_query_string
    calls = fc_http((m, u, h, b) -> (201, "")) do
        JuangoCMS.purge(backends["cloudfront"], "http://www.example.com?query=value")
    end
    @test length(calls) == 1 && fc_invalidation_paths(calls[1][4]) == ["/?query=value"]

    # test_cloudfront_purge_batch_with_query_strings
    calls = fc_http((m, u, h, b) -> (201, "")) do
        JuangoCMS.purge_batch(backends["cloudfront"], ["http://www.example.com/path/to/page?query=value", "http://www.example.com/another/path",
                                             "http://www.example.com?root=query"])
    end
    @test length(calls) == 1
    @test occursin("/distribution/frontend/", calls[1][2])
    @test sort(fc_invalidation_paths(calls[1][4])) == ["/?root=query", "/another/path", "/path/to/page?query=value"]
    # (an error answer is logged for each path)
    logs = fc_logs(; level = "ERROR") do
        fc_http((m, u, h, b) -> (403, "<ErrorResponse><Error><Code>AccessDenied</Code><Message>No</Message></Error></ErrorResponse>")) do
            JuangoCMS.purge(backends["cloudfront"], "http://www.example.com/a")
        end
    end
    @test logs == ["Couldn't purge path '/a' from CloudFront (DistributionId=frontend). ClientError: AccessDenied No"]

    # test_multiple
    two = Dict("varnish" => Dict("BACKEND" => "wagtail.contrib.frontend_cache.backends.HTTPBackend", "LOCATION" => "http://localhost:8000/"),
               "cloudflare" => Dict("BACKEND" => "wagtail.contrib.frontend_cache.backends.CloudflareBackend", "EMAIL" => "test@test.com",
                                    "API_KEY" => "this is the api key", "ZONEID" => "this is a zone id"))
    @test Set(keys(get_backends(; backend_settings = two))) == Set(["varnish", "cloudflare"])

    # test_filter
    @test Set(keys(get_backends(; backend_settings = two, backends = ["cloudflare"]))) == Set(["cloudflare"])

    # test_backwards_compatibility
    override_settings(; WAGTAILFRONTENDCACHE_LOCATION = "http://localhost:8000") do
        backends = get_backends()
        @test Set(keys(backends)) == Set(["default"])
        @test backends["default"] isa HTTPBackend
        @test backends["default"].cache_scheme == "http"
        @test backends["default"].cache_netloc == "localhost:8000"
    end
    # (a backend given as its type, and one that doesn't exist)
    @test get_backends(; backend_settings = Dict("v" => Dict("BACKEND" => HTTPBackend, "LOCATION" => "https://cache")))["v"].cache_scheme == "https"
    @test_throws Juango.ImproperlyConfigured get_backends(; backend_settings = Dict("v" => Dict("BACKEND" => "no.such.Backend")))
end

@testset "TestCachePurgingFunctions" begin
    fc_block(; CACHES = Dict("default" => Dict(:backend => :dummy))) do
        # test_purge_url_from_cache
        purge_url_from_cache("http://localhost/foo")
        @test FC_PURGED == Set(["http://localhost/foo"])
        empty!(FC_PURGED)
        # test_purge_urls_from_cache
        purge_urls_from_cache(["http://localhost/foo", "http://localhost/bar"])
        @test FC_PURGED == Set(["http://localhost/foo", "http://localhost/bar"])
        empty!(FC_PURGED)

        # test_purge_page_from_cache (no cache object: a query for the site root paths)
        page = spage("/home/events/")
        @test nq(() -> purge_page_from_cache(page)) == 1
        @test FC_PURGED == Set(["http://localhost/events/", "http://localhost/events/past/"])
        empty!(FC_PURGED)
        # test_purge_page_from_cache_with_shared_cache_object
        page = spage("/home/events/")
        JuangoCMS.prime_site_root_paths!(page)
        @test nq(() -> purge_page_from_cache(page; cache_object = page)) == 0
        @test FC_PURGED == Set(["http://localhost/events/", "http://localhost/events/past/"])
        empty!(FC_PURGED)

        # test_purge_pages_from_cache
        pages = collect(of_type(objects(Page), CT.EventPage))
        @test nq(() -> purge_pages_from_cache(pages)) == 1
        @test FC_PURGED == FC_EVENTPAGE_URLS
        empty!(FC_PURGED)
        # test_purge_pages_from_cache_with_shared_cache_object
        pages = collect(of_type(objects(Page), CT.EventPage))
        cache_object = pages[1]
        JuangoCMS.prime_site_root_paths!(cache_object)
        @test nq(() -> purge_pages_from_cache(pages; cache_object = cache_object)) == 0
        @test FC_PURGED == FC_EVENTPAGE_URLS
        empty!(FC_PURGED)

        # test_purge_batch
        page = spage("/home/events/")
        batch = PurgeBatch()
        @test nq(() -> add_page!(batch, page)) == 1
        add_url!(batch, "http://localhost/foo")
        purge!(batch)
        @test FC_PURGED == Set(["http://localhost/events/", "http://localhost/events/past/", "http://localhost/foo"])
        empty!(FC_PURGED)

        # test_purge_batch_with_multiple_pages
        pages = collect(of_type(objects(Page), CT.EventPage))
        batch = PurgeBatch()
        @test nq(() -> add_pages!(batch, pages)) == 1
        purge!(batch)
        @test FC_PURGED == FC_EVENTPAGE_URLS
        empty!(FC_PURGED)

        # test_multiple_purge_batches_with_shared_cache_object
        pages = collect(of_type(objects(Page), CT.EventPage))
        cache_object = pages[1]
        JuangoCMS.prime_site_root_paths!(cache_object)
        batch = PurgeBatch(; cache_object = cache_object)
        @test nq(() -> add_pages!(batch, pages)) == 0
        purge!(batch)
        @test FC_PURGED == FC_EVENTPAGE_URLS
        empty!(FC_PURGED)

        # test_invalidate_specific_location
        override_settings(; WAGTAILFRONTENDCACHE = Dict("varnish" => Dict("BACKEND" => FcTests.MockBackend, "HOSTNAMES" => ["example.com"]))) do
            logs = fc_logs() do
                purge_url_from_cache("http://localhost/foo")
            end
            @test isempty(FC_PURGED)
            @test occursin("Unable to find purge backend for localhost", logs[1])
            purge_url_from_cache("http://example.com/foo")
            @test FC_PURGED == Set(["http://example.com/foo"])
        end
        empty!(FC_PURGED)
        # (inside a transaction, the purge waits for the commit, as Wagtail's task enqueued on commit)
        atomic() do
            purge_url_from_cache("http://localhost/later")
            @test isempty(FC_PURGED)
        end
        @test FC_PURGED == Set(["http://localhost/later"])
    end
end

@testset "TestCloudflareCachePurgingFunctions" begin
    # test_cloudflare_purge_batch_chunked (Wagtail's MockCloudflareBackend: here Cloudflare's requests are answered)
    fc_block(; WAGTAILFRONTENDCACHE = Dict("cloudflare" => Dict("BACKEND" => "wagtail.contrib.frontend_cache.backends.CloudflareBackend",
                                                                "ZONEID" => "zone", "BEARER_TOKEN" => "token"))) do
        urls = ["https://localhost/foo$i" for i in 1:64]
        calls = fc_http() do
            batch = PurgeBatch()
            add_urls!(batch, urls)
            purge!(batch)
        end
        chunks = [Juango.JSON.parse(c[4])["files"] for c in calls]
        @test all(ch -> length(ch) <= 30, chunks)
        @test Set(reduce(vcat, chunks)) == Set(urls) && sum(length, chunks) == 64
        @test all(c -> c[2] == "https://api.cloudflare.com/client/v4/zones/zone/purge_cache" && ("Authorization" => "Bearer token") in c[3], calls)
    end
end
@testset "TestCloudflarePurgeBatchSize" begin
    # test_default_purge_batch_size
    urls = ["https://localhost/foo$i" for i in 0:64]
    chunks = fc_chunks(fc_http(() -> JuangoCMS.purge_batch(fc_cloudflare(), urls)))
    @test length.(chunks) == [30, 30, 5]
    @test reduce(vcat, chunks) == urls
    # test_custom_purge_batch_size
    urls = ["https://localhost/foo$i" for i in 0:249]
    chunks = fc_chunks(fc_http(() -> JuangoCMS.purge_batch(fc_cloudflare(; PURGE_BATCH_SIZE = 100), urls)))
    @test length.(chunks) == [100, 100, 50]
    # test_invalid_purge_batch_size
    for value in Any[0, "100", true]
        err = try
            fc_cloudflare(; PURGE_BATCH_SIZE = value)
            nothing
        catch e
            e
        end
        @test err isa Juango.ImproperlyConfigured && occursin("'PURGE_BATCH_SIZE' must be a positive integer", sprint(showerror, err))
    end
    # (Cloudflare's errors are logged)
    logs = fc_logs(; level = "ERROR") do
        fc_http((m, u, h, b) -> (200, "{\"success\": false, \"errors\": [{\"message\": \"bad zone\"}]}")) do
            JuangoCMS.purge(fc_cloudflare(), "https://localhost/x")
        end
    end
    @test logs == ["Couldn't purge 'https://localhost/x' from Cloudflare. Cloudflare errors 'bad zone'"]
end

const FC_MULTILANG_URLCONF = Any[Juango.path("admin/", cms_admin_urls()), Juango.i18n_patterns(cms_urls()...)]
const FC_LANGUAGES = [("en", "English"), ("fr", "French"), ("pt-br", "Portuguese (Brazil)")]

@testset "TestCachePurgingSignals" begin
    fc_block() do
        # test_purge_on_publish
        page = spage("/home/events/")
        publish!(save_revision!(page))
        @test FC_PURGED == Set(["http://localhost/events/", "http://localhost/events/past/"])
    end
    fc_block() do
        # test_purge_on_unpublish
        page = spage("/home/events/")
        unpublish!(page)
        @test FC_PURGED == Set(["http://localhost/events/", "http://localhost/events/past/"])
    end
    fc_block() do
        # test_purge_with_unroutable_page
        root = page_at("/")
        page = add_child!(root, CT.EventIndex(; title = "new top-level page"))
        publish!(save_revision!(page))
        @test isempty(FC_PURGED)
    end
    fc_block(; ROOT_URLCONF = FC_MULTILANG_URLCONF, LANGUAGE_CODE = "en", LANGUAGES = FC_LANGUAGES,
             WAGTAILFRONTENDCACHE_LANGUAGES = ["en", "fr", "pt-br"]) do
        # test_purge_on_publish_in_multilang_env
        page = spage("/home/events/")
        publish!(save_revision!(page))
        @test FC_PURGED == Set(["http://localhost/en/events/", "http://localhost/en/events/past/", "http://localhost/fr/events/",
                                "http://localhost/fr/events/past/", "http://localhost/pt-br/events/", "http://localhost/pt-br/events/past/"])
    end
    fc_block(; ROOT_URLCONF = FC_MULTILANG_URLCONF, LANGUAGE_CODE = "en", LANGUAGES = FC_LANGUAGES, WAGTAIL_I18N_ENABLED = true,
             WAGTAIL_CONTENT_LANGUAGES = [("en", "English"), ("fr", "French")]) do
        # test_purge_on_publish_with_i18n_enabled
        JuangoCMS.clear_site_root_paths_cache!()
        page = spage("/home/events/")
        publish!(save_revision!(page))
        @test FC_PURGED == Set(["http://localhost/en/events/", "http://localhost/en/events/past/", "http://localhost/fr/events/",
                                "http://localhost/fr/events/past/"])
    end
    fc_block(; ROOT_URLCONF = FC_MULTILANG_URLCONF, LANGUAGE_CODE = "en", LANGUAGES = FC_LANGUAGES,
             WAGTAIL_CONTENT_LANGUAGES = [("en", "English"), ("fr", "French")]) do
        # test_purge_on_publish_without_i18n_enabled (WAGTAIL_CONTENT_LANGUAGES is ignored without WAGTAIL_I18N_ENABLED)
        JuangoCMS.clear_site_root_paths_cache!()
        page = spage("/home/events/")
        publish!(save_revision!(page))
        @test FC_PURGED == Set(["http://localhost/en/events/", "http://localhost/en/events/past/"])
    end
    fc_block() do
        # test_purge_on_move
        page = spage("/home/events/christmas/")
        target = page_at("/home/events/saint-patrick/")
        move_page!(page, target, "first-child")
        @test FC_PURGED == Set(["http://localhost/events/saint-patrick/christmas/", "http://localhost/events/christmas/"])
    end
    fc_block() do
        # test_purge_on_slug_change
        page = spage("/home/events/christmas/")
        page.slug = "crimbo"
        save_page!(page)
        @test FC_PURGED == Set(["http://localhost/events/christmas/", "http://localhost/events/crimbo/"])
    end
    fc_block() do
        # (deleting a live page unpublishes it: its URLs are purged, as Wagtail's pre_delete handler sends page_unpublished)
        delete_page!(spage("/home/events/christmas/"))
        @test FC_PURGED == Set(["http://localhost/events/christmas/"])
    end
    # (without the app installed, nothing is purged on publish; the functions still purge)
    cms_block() do
        override_settings(; WAGTAILFRONTENDCACHE = FC_MOCK_SETTINGS) do
            empty!(FC_PURGED)
            publish!(save_revision!(spage("/home/events/")))
            @test isempty(FC_PURGED)
            purge_page_from_cache(spage("/home/events/"))
            @test FC_PURGED == Set(["http://localhost/events/", "http://localhost/events/past/"])
        end
    end
end

@testset "TestPurgeBatchClass" begin
    cms_block() do
        # test_add_url
        batch = PurgeBatch()
        add_url!(batch, "http://localhost/foo")
        @test batch.urls == Set(["http://localhost/foo"])
        # test_add_urls
        batch = PurgeBatch()
        add_urls!(batch, ["http://localhost/foo", "http://localhost/bar"])
        @test batch.urls == Set(["http://localhost/foo", "http://localhost/bar"])
        # test_add_page
        page = spage("/home/events/")
        batch = PurgeBatch()
        add_page!(batch, page)
        @test batch.urls == Set(["http://localhost/events/", "http://localhost/events/past/"])
        # test_add_pages
        batch = PurgeBatch()
        add_pages!(batch, objects(CT.EventIndex))
        @test batch.urls == Set(["http://localhost/events/", "http://localhost/events/past/"])
        # test_multiple_calls
        page = spage("/home/events/")
        batch = PurgeBatch()
        add_page!(batch, page)
        add_url!(batch, "http://localhost/foo")
        purge!(batch)
        @test batch.urls == Set(["http://localhost/events/", "http://localhost/events/past/", "http://localhost/foo"])
        # test_http_error_on_cloudflare_purge_batch
        backend_settings = Dict("cloudflare" => Dict("BACKEND" => "wagtail.contrib.frontend_cache.backends.CloudflareBackend",
                                                     "EMAIL" => "test@test.com", "API_KEY" => "this is the api key", "ZONEID" => "this is a zone id"))
        batch = PurgeBatch()
        add_url!(batch, "http://localhost/events/")
        logs = fc_logs(; level = "ERROR") do
            fc_http((m, u, h, b) -> (500, "Internal Server Error")) do
                purge!(batch; backend_settings = backend_settings)
            end
        end
        @test occursin("Couldn't purge 'http://localhost/events/' from Cloudflare. HTTPError: 500", logs[1])
    end
end
