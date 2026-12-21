# The test suite, split by area into files that each run on their own (`julia --project=test
# test/orm.jl`). Here the files run in JUANGO_TEST_JOBS processes at once (default 3), one group of
# files per process: a process compiles Juango's code paths once for all its files, and peaks at
# about 1.5-2 GB. The groups are balanced by each file's time in the last full run (file_times.txt),
# longest first. See CLAUDE.md before raising JUANGO_TEST_JOBS.
using Test

const FILES = [
    "orm", "db", "migrations", "django_signals", "django_serializers", "django_proxy_model_inheritance", "django_backends", "django_db_typecasts",
    "django_postgres_array", "django_postgres_hstore", "django_postgres_ranges", "django_postgres_aggregates", "django_postgres_search", "django_postgres_trigram", "django_postgres_constraints", "django_postgres_indexes",
    "django_postgres_operations", "django_timezones", "django_timezones_db", "django_orm5", "django_multiple_database", "django_extra_regress", "views", "admin",
    "django_templates", "django_migrations", "django_custom_migration_operations", "django_auth", "django_auth_backends", "django_contenttypes", "django_guardian", "django_axes", "django_otp", "django_htmx",
    "django_ratelimit", "django_taggit", "django_filter", "django_tables2", "django_treebeard", "django_socialaccount", "django_generic_views", "django_shortcuts", "django_view_tests", "django_test_client",
    "django_test_client_regress", "django_flatpages", "django_sites", "django_signed_cookies", "django_context_processors", "django_introspection", "django_foreign_object", "django_admin2",
    "django_middleware2", "django_cors", "django_fixtures_regress", "django_inspectdb", "django_urlpatterns_reverse", "django_script_prefix", "../lib/JuangoGIS/test/django_gis_raster", "../lib/JuangoGIS/test/django_gis_geoip2",
    "../lib/JuangoGIS/test/django_gis_gdal_geom", "../lib/JuangoGIS/test/django_gis_gdal_envelope", "../lib/JuangoGIS/test/django_gis_gdal_srs", "services", "django_forms", "django_admin", "django_csrf", "django_sessions",
    "django_urls", "django_middleware", "django_httpwrappers", "django_pagination", "django_messages", "django_signing", "django_handlers", "django_i18n",
    "django_i18n_patterns", "django_i18n_formats", "django_orm6", "django_validation", "django_composite_pk", "django_modeladmin", "django_admin_inlines", "django_admin_widgets",
    "django_admin_views", "django_admin_custom", "django_admin_actions", "django_admin_filters", "django_admin_registration", "django_generic_inline_admin", "django_admin_docs", "django_admin_checks", "django_user_commands", "django_model_meta", "django_file_uploads",
    "django_tasks", "django_template_backends", "django_db_utils", "django_dbshell", "django_shell", "django_admin_scripts", "django_bash_completion", "django_field_subclassing",
    "django_field_deconstruction", "django_model_package", "django_migration_test_data_persistence", "django_queryset_pickle", "django_fixtures_model_package", "django_test_runner", "django_project_template", "../lib/JuangoGIS/test/django_gis_measure",
    "../lib/JuangoGIS/test/django_gis_functions", "../lib/JuangoGIS/test/django_gis_geoapp", "../lib/JuangoGIS/test/django_gis_distapp", "../lib/JuangoGIS/test/django_gis_geogapp", "../lib/JuangoGIS/test/django_gis_relatedapp", "../lib/JuangoGIS/test/django_gis_migrations", "../lib/JuangoGIS/test/django_gis_forms", "../lib/JuangoGIS/test/django_gis_inspect_admin",
    "../lib/JuangoGIS/test/django_gis_geos", "../lib/JuangoGIS/test/django_gis_geoapp_more", "../lib/JuangoGIS/test/django_gis_3d", "../lib/JuangoGIS/test/django_gis_ops", "../lib/JuangoGIS/test/django_gis_layermap", "../lib/JuangoGIS/test/django_gis_mysql", "templates", "forms", "django_orm",
    "django_humanize", "django_validators", "django_mail", "django_cache", "django_sitemaps", "django_syndication", "django_decorators", "django_file_storage",
    "django_s3storage", "django_cloudstorages", "django_sftpstorage", "django_i18n_tools", "django_orm2", "django_orm3", "django_orm4", "django_orm7", "django_orm8", "django_orm9", "django_forms2",
    "django_widgets", "django_forms_renderers", "django_test_utils", "django_check_framework", "django_settings_tests", "django_staticfiles", "django_requests", "django_logging", "django_invalid_models",
    "django_utils_html", "django_utils_text", "django_utils_timesince", "django_utils_dateparse", "django_utils_http", "django_utils_crypto", "django_utils_dateformat", "django_utils_encoding",
    "django_utils_safestring", "django_utils_lorem", "django_utils_csp", "django_utils_os", "django_utils_feedgenerator", "django_utils_decorators", "django_files", "django_test_exceptions",
    "django_servers", "django_app_loading", "../lib/JuangoREST/test/django_restframework", "../lib/JuangoREST/test/drf_serializers", "../lib/JuangoREST/test/drf_views", "../lib/JuangoREST/test/drf_routers", "../lib/JuangoREST/test/drf_pagination", "../lib/JuangoREST/test/drf_renderers", "../lib/JuangoREST/test/drf_schemas", "../lib/JuangoREST/test/drf_settings", "../lib/JuangoREST/test/typedapi", "../lib/JuangoGIS/test/gis", "../lib/JuangoCMS/test/cms_pages", "../lib/JuangoCMS/test/cms_blocks", "../lib/JuangoCMS/test/cms_table_blocks", "../lib/JuangoCMS/test/cms_panels_ui", "../lib/JuangoCMS/test/cms_stream_editor", "../lib/JuangoCMS/test/cms_specific", "../lib/JuangoCMS/test/cms_images", "../lib/JuangoCMS/test/cms_avif", "../lib/JuangoCMS/test/cms_editor", "../lib/JuangoCMS/test/cms_admin", "../lib/JuangoCMS/test/cms_policies", "../lib/JuangoCMS/test/cms_images_admin", "../lib/JuangoCMS/test/cms_cluster", "../lib/JuangoCMS/test/cms_inline", "../lib/JuangoCMS/test/cms_inline_extras", "../lib/JuangoCMS/test/cms_tag_widgets", "../lib/JuangoCMS/test/cms_documents", "../lib/JuangoCMS/test/cms_documents_admin", "../lib/JuangoCMS/test/cms_redirects", "../lib/JuangoCMS/test/cms_redirects_admin", "../lib/JuangoCMS/test/cms_settings", "../lib/JuangoCMS/test/cms_settings_admin", "../lib/JuangoCMS/test/cms_snippets", "../lib/JuangoCMS/test/cms_snippets_views", "../lib/JuangoCMS/test/cms_snippets_revisions", "../lib/JuangoCMS/test/cms_snippets_viewset", "../lib/JuangoCMS/test/cms_forms", "../lib/JuangoCMS/test/cms_forms_views", "../lib/JuangoCMS/test/cms_forms_admin", "../lib/JuangoCMS/test/cms_privacy", "../lib/JuangoCMS/test/cms_aliases", "../lib/JuangoCMS/test/cms_search", "../lib/JuangoCMS/test/cms_search_backends", "../lib/JuangoCMS/test/cms_search_pages", "../lib/JuangoCMS/test/cms_audit_log", "../lib/JuangoCMS/test/cms_compare", "../lib/JuangoCMS/test/cms_workflows", "../lib/JuangoCMS/test/cms_workflows_admin", "../lib/JuangoCMS/test/cms_locales", "../lib/JuangoCMS/test/cms_translations", "../lib/JuangoCMS/test/cms_translations_admin", "../lib/JuangoCMS/test/cms_translations_snippets", "../lib/JuangoCMS/test/cms_references", "../lib/JuangoCMS/test/cms_menu", "../lib/JuangoCMS/test/cms_explorer", "../lib/JuangoCMS/test/cms_bulk_actions", "../lib/JuangoCMS/test/cms_autosave", "../lib/JuangoCMS/test/cms_previews", "../lib/JuangoCMS/test/cms_userbar", "../lib/JuangoCMS/test/cms_collections", "../lib/JuangoCMS/test/cms_users", "../lib/JuangoCMS/test/cms_widgets", "../lib/JuangoCMS/test/cms_comments", "../lib/JuangoCMS/test/cms_snippets_workflows", "../lib/JuangoCMS/test/cms_routable", "../lib/JuangoCMS/test/cms_page_responses", "../lib/JuangoCMS/test/cms_test_utils", "../lib/JuangoCMS/test/cms_admin_ui", "../lib/JuangoCMS/test/cms_contrib_gaps", "../lib/JuangoCMS/test/cms_streamfield_migrations", "../lib/JuangoCMS/test/cms_base_page", "../lib/JuangoCMS/test/cms_admin_viewsets", "../lib/JuangoCMS/test/cms_frontend_cache", "../lib/JuangoCMS/test/cms_history", "../lib/JuangoCMS/test/cms_choose_parent", "../lib/JuangoCMS/test/cms_sitemaps", "../lib/JuangoCMS/test/cms_account", "../lib/JuangoCMS/test/cms_api_pages", "../lib/JuangoCMS/test/cms_api_pages_detail", "../lib/JuangoCMS/test/cms_api_images", "../lib/JuangoCMS/test/cms_api_documents", "../lib/JuangoCMS/test/cms_search_fuzzy", "../lib/JuangoCMS/test/cms_search_fuzzy_terms", "../lib/JuangoCMS/test/cms_search_promotions", "../lib/JuangoCMS/test/cms_settings_previews", "../lib/JuangoCMS/test/cms_editing_sessions", "../lib/JuangoCMS/test/cms_users_bulk_actions", "../lib/JuangoCMS/test/cms_admin_auth", "../lib/JuangoCMS/test/cms_workflows_snippets", "../lib/JuangoCMS/test/cms_api_admin", "../lib/JuangoCMS/test/cms_viewset_features", "../lib/JuangoCMS/test/cms_editor_extras", "../lib/JuangoCMS/test/cms_page_viewsets", "../lib/JuangoCMS/test/cms_admin_extras", "../lib/JuangoCMS/test/cms_icons", "../lib/JuangoCMS/test/cms_embeds", "../lib/JuangoCMS/test/cms_richtext_input", "../lib/JuangoCMS/test/cms_dashboard", "../lib/JuangoCMS/test/cms_admin_hooks", "../lib/JuangoCMS/test/cms_api_snippets", "../lib/JuangoCMS/test/cms_api_v3_writes", "../lib/JuangoCMS/test/cms_api_v3_pages", "../lib/JuangoCMS/test/cms_api_v3_media", "../lib/JuangoCMS/test/cms_api_v3_misc", "../lib/JuangoCMS/test/cms_reports", "../lib/JuangoCMS/test/cms_api_tokens_admin", "django_history", "docx", "pdf"]
const JOBS = parse(Int, get(ENV, "JUANGO_TEST_JOBS", "3"))
# browser tests of live.js and the CMS editor (they need chromium and node): JUANGO_BROWSER_TESTS=1
get(ENV, "JUANGO_BROWSER_TESTS", "") == "1" && push!(FILES, "browser", "../lib/JuangoCMS/test/cms_browser")

const TIMES_FILE = joinpath(@__DIR__, "file_times.txt")
const FILE_TIMES = Dict{String,Float64}()
for l in eachline(TIMES_FILE)
    (startswith(l, "#") || isempty(strip(l))) && continue
    n, t = split(l)
    FILE_TIMES[n] = parse(Float64, t)
end
file_time(f) = get(FILE_TIMES, basename(f), 10.0)

"The files in `n` groups of about equal time: each file, longest first, goes to the group with the least so far."
function balanced_groups(files, n)
    groups = [String[] for _ in 1:max(1, min(n, length(files)))]
    load = zeros(length(groups))
    for f in sort(files; by = file_time, rev = true)
        i = argmin(load)
        push!(groups[i], f)
        load[i] += file_time(f)
    end
    groups
end
const GROUPS = balanced_groups(FILES, JOBS)

const RUNNER = """
failed = String[]
times = String[]
for f in ARGS
    t0 = time()
    try
        include(f)
    catch e
        push!(failed, basename(f))
        e isa LoadError && e.error isa Test.TestSetException || showerror(stderr, e, catch_backtrace())
    end
    push!(times, string(basename(f), " ", round(Int, time() - t0), " s"))
end
println("file times (the first includes loading Juango): ", join(times, ", "))
isempty(failed) || (println(stderr, "\\nFAILED: ", join(failed, ", ")); exit(1))
"""

function run_group(files)
    paths = [joinpath(@__DIR__, f * ".jl") for f in files]
    cmd = `$(Base.julia_cmd()) --heap-size-hint=1500M --project=$(Base.active_project()) -e "using Test; $RUNNER" $paths`
    out = IOBuffer()
    t = @elapsed ok = success(pipeline(cmd; stdout = out, stderr = out))
    files, ok, t, String(take!(out))
end

const PRINT_LOCK = ReentrantLock()
results = asyncmap(GROUPS; ntasks = length(GROUPS)) do files
    r = run_group(files)
    lock(PRINT_LOCK) do                       # whole groups at a time, so the output doesn't interleave
        println("\n=== ", join(files, ", "), " (", round(Int, r[3]), " s) ===")
        print(r[4])
        flush(stdout)
    end
    r
end

println()
for (files, ok, t, _) in results
    println(rpad(join(files, ", "), 24), lpad(round(Int, t), 5), " s  ", ok ? "ok" : "FAILED")
end
# JUANGO_TEST_UPDATE_TIMES=1: file_times.txt from this run's times (a full SQLite run's, so the groups stay balanced)
if get(ENV, "JUANGO_TEST_UPDATE_TIMES", "") == "1"
    times = Dict{String,Int}()
    for (_, _, _, out) in results, m in eachmatch(r"file times[^:]*: (.*)", out), item in split(m[1], ", ")
        n, t = split(item)
        times[replace(n, r"\.jl$" => "")] = parse(Int, t)
    end
    header = filter(l -> startswith(l, "#"), readlines(TIMES_FILE))
    open(TIMES_FILE, "w") do io
        foreach(l -> println(io, l), header)
        foreach(n -> println(io, n, " ", times[n]), sort(collect(keys(times))))
    end
end
@testset "Juango" begin
    for (files, ok, _, _) in results
        @test ok
    end
end
