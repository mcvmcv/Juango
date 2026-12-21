# Django's staticfiles_tests, ported (#227, part): test_storage's TestHashedFiles and TestCollectionManifestStorage
# (manifest storage: references rewritten to hashed names, comments and strings skipped, fragments and queries kept,
# source maps, the passes limit, missing references), with Django's fixture files written out here.
# julia --project=test test/django_staticfiles.jl   (see setup.jl)
#
# Juango's hashes are SHA-256 (Django's MD5), so the expected names come from the manifest rather than literals.
# Each test keeps its Django name in a comment.
@isdefined(TEST_SETUP_DONE) || include("setup.jl")

const DSF_FILES = Dict(
    "test/file.txt" => "In STATICFILES_DIRS directory.\n",
    "cached/other.css" => "",
    "cached/styles.css" => "@import url(\"other.css\");\n",
    "cached/styles_insensitive.css" => "@IMporT uRL(\"other.css\");\n",
    "cached/import.css" => "@import 'styles.css';\n",
    "cached/url.css" => "@import url(\"https://www.djangoproject.com/m/css/base.css\");\n",
    "cached/img/relative.png" => "PNG1",
    "cached/css/img/window.png" => "PNG1",
    "cached/css/window.css" => "body {\n    background: #d3d6d8 url(\"img/window.png\");\n}\n",
    "cached/css/fonts/font.eot" => "EOT", "cached/css/fonts/font.svg" => "<svg/>",
    "cached/relative.css" => "@import url(\"../cached/styles.css\");\n@import url(\"absolute.css\");\n@import url(\"absolute.css#eggs\");\nbody {\n    background: #d3d6d8 url(img/relative.png);\n}\n",
    "cached/absolute.css" => "@import url(\"/static/cached/styles.css\");\n@import url(\"/static/styles_root.css\");\nbody {\n    background: #d3d6d8 url(/static/cached/img/relative.png);\n}\n",
    "styles_root.css" => "/* see cached/absolute.css and absolute_root.css */\n",
    "absolute_root.css" => "@import url(\"/static/styles_root.css\");\n",
    "cached/css/fragments.css" => """@font-face {
    font-family: "test";
    src: url('fonts/font.eot?#iefix') format('embedded-opentype'),
         url('fonts/font.svg#webfontIyfZbseF') format('svg'),
         url('fonts/font.svg#path/to/../../fonts/font.svg') format('svg'),
         url('data:font/woff;charset=utf-8;base64,d09GRgABAAAAADJoAA0AAAAAR2QAAQAAAAAAAAAAAAA');
}
div {
    behavior: url("#default#VML");
}
""",
    "cached/css/ignored.css" => """body {
    background: url("#foobar");
    background: url("http:foobar");
    background: url("https:foobar");
    background: url("data:foobar");
    background: url("chrome:foobar");
    background: url("//foobar");
    background: url();
}

/* @import url("non_exist.css") */

/* url("non_exist.png") */

/*

@import url("non_exist.css")

url("non_exist.png")

@import url(other.css)

*/

body {
    background: #d3d6d8 /*url("does.not.exist.png")*/ url(/static/cached/img/relative.png);
}

body {
    background: #d3d6d8 /* url("does.not.exist.png") */ url(/static/cached/img/relative.png) /*url("does.not.exist.either.png")*/;
}

body {
    content: "url(non_exist.png)";
    content: 'url(non_exist.png)';
}

/* Tailwind-style selector */
.tw\\:bg-\\[url\\(\\'non_exist.png\\'\\)\\] { background: url(../img/relative.png); }
body { font-family: 'sans-serif'; }
""",
    "cached/data_uri_with_nested_url.css" => "#example {\n    background-image: url(\"data:image/svg+xml,url(%23b) url(%23c)\");\n}\n",
    "cached/source_map.css" => "* {outline: 1px solid red;}\n/*# sourceMappingURL=source_map.css.map*/\n",
    "cached/source_map_tabs.css" => "* {outline: 1px solid red;}\n/*#\tsourceMappingURL=source_map.css.map\t*/\n",
    "cached/source_map_sensitive.css" => "* {outline: 1px solid red;}\n/*# sOuRcEMaPpInGURL=source_map.css.map */\n",
    "cached/source_map_data_uri.css" => "* {outline: 1px solid red;}\n/*# sourceMappingURL=data:application/json;charset=utf8;base64,eyJ2ZXJzaW9uIjozLCJzb3VyY2VzIjpbIl9zcmMv*/\n",
    "cached/source_map.css.map" => "{}", "cached/source_map.js.map" => "{}",
    "cached/source_map.js" => "//# sourceMappingURL=source_map.js.map\nlet a_variable = 1;\n",
    "cached/source_map_trailing_whitespace.js" => "//# sourceMappingURL=source_map.js.map\t \nlet a_variable = 1;\n",
    "cached/source_map_sensitive.js" => "//# sOuRcEMaPpInGURL=source_map.js.map\nlet a_variable = 1;\n",
    "cached/source_map_data_uri.js" => "//# sourceMappingURL=data:application/json;charset=utf8;base64,eyJ2ZXJzaW9uIjozLCJzb3VyY2VzIjpbIl9zcmMv\nlet a_variable = 1;\n",
    "test/nonascii.css" => "body { background: url('window.png'); }\n.snowman:before { content: \"☃\"; }\n",
    "test/window.png" => "PNG2")
function dsf_tree(files)
    d = mktempdir()
    for (k, v) in files
        mkpath(dirname(joinpath(d, k))); write(joinpath(d, k), v)
    end
    d
end
"collectstatic of these files into a new STATIC_ROOT: (root, manifest paths, stderr, error)."
function dsf_collect(files; kw...)
    src, root = dsf_tree(files), mktempdir()
    err = IOBuffer()
    e = override_settings(; STATIC_DIRS = [src], STATIC_ROOT = root, STATICFILES_STORAGE = :manifest, STATIC_URL = "/static/",
                          STATICFILES_FINDERS = Any[Juango.FileSystemFinder()], kw...) do
        try
            call_command("collectstatic"; stderr = err)
            nothing
        catch e
            e isa CommandError || rethrow()
            e
        end
    end
    mf = joinpath(root, "staticfiles.json")
    paths = isfile(mf) ? Dict{String,String}(Juango.JSON.parse(read(mf, String))["paths"]) : Dict{String,String}()
    (root, paths, String(take!(err)), e)
end

@testset "django staticfiles_tests: TestHashedFiles (manifest storage)" begin
    root, P, _, e = dsf_collect(DSF_FILES)
    @test e === nothing
    rd(n) = read(joinpath(root, P[n]), String)
    h(n) = basename(P[n])
    # test_template_tag_return: hashed names with DEBUG off; a directory as it is; a missing file is an error
    override_settings(STATIC_ROOT = root, STATICFILES_STORAGE = :manifest, DEBUG = false, STATIC_URL = "/static/") do
        @test Juango.static_url("test/file.txt") == "/static/" * P["test/file.txt"]
        @test Juango.static_url("cached/styles.css") == "/static/" * P["cached/styles.css"]
        @test Juango.static_url("path/") == "/static/path/" && Juango.static_url("path/?query") == "/static/path/?query"
        @test_throws "Missing staticfiles manifest entry for 'does/not/exist.png'" Juango.static_url("does/not/exist.png")
        # test_path_with_querystring, test_path_with_fragment
        @test Juango.static_url("cached/styles.css?spam=eggs") == "/static/" * P["cached/styles.css"] * "?spam=eggs"
        @test Juango.static_url("cached/styles.css#eggs") == "/static/" * P["cached/styles.css"] * "#eggs"
    end
    @test occursin(r"^test/file\.[0-9a-f]{12}\.txt$", P["test/file.txt"])
    # test_template_tag_simple_content: the reference rewritten, as url("...")
    c = rd("cached/styles.css")
    @test !occursin("cached/other.css", c) && occursin("@import url(\"$(h("cached/other.css"))\")", c)
    # test_css_import_case_insensitive
    @test occursin(h("cached/other.css"), rd("cached/styles_insensitive.css"))
    # test_path_ignored_completely: schemes, fragments, comments and strings are left alone
    c = rd("cached/css/ignored.css")
    for s in ("#foobar", "http:foobar", "https:foobar", "data:foobar", "chrome:foobar", "//foobar", "url()",
              "/* @import url(\"non_exist.css\") */", "/* url(\"non_exist.png\") */", "@import url(\"non_exist.css\")",
              "url(\"non_exist.png\")", "@import url(other.css)", "content: \"url(non_exist.png)\";", "content: 'url(non_exist.png)';")
        @test occursin(s, c)
    end
    png = h("cached/img/relative.png")
    @test occursin("background: #d3d6d8 /*url(\"does.not.exist.png\")*/ url(\"/static/cached/img/$png\");", c)
    @test occursin("background: #d3d6d8 /* url(\"does.not.exist.png\") */ url(\"/static/cached/img/$png\") /*url(\"does.not.exist.either.png\")*/", c)
    @test occursin(raw".tw\:bg-\[url\(\'non_exist.png\'\)\] { background: url(" * "\"../img/$png\"); }", c)
    # test_path_with_querystring_and_fragment
    c = rd("cached/css/fragments.css")
    eot, svg = h("cached/css/fonts/font.eot"), h("cached/css/fonts/font.svg")
    @test occursin("fonts/$eot?#iefix", c) && occursin("fonts/$svg#webfontIyfZbseF", c) && occursin("fonts/$svg#path/to/../../fonts/font.svg", c)
    @test occursin("data:font/woff;charset=utf-8;base64,d09GRgABAAAAADJoAA0AAAAAR2QAAQAAAAAAAAAAAAA", c) && occursin("#default#VML", c)
    # test_template_tag_absolute, test_template_tag_absolute_root
    c = rd("cached/absolute.css")
    @test !occursin("/static/cached/styles.css", c) && occursin("/static/cached/" * h("cached/styles.css"), c)
    @test occursin("/static/" * P["styles_root.css"], c) && occursin("/static/cached/img/$png", c)
    @test occursin("/static/" * P["styles_root.css"], rd("absolute_root.css"))
    # test_template_tag_relative: the path as written, the name hashed
    c = rd("cached/relative.css")
    @test !occursin("../cached/styles.css\"", c) && !occursin("url(img/relative.png)", c)
    @test occursin("url(\"img/$png\")", c) && occursin("../cached/" * h("cached/styles.css"), c) && occursin(h("cached/absolute.css") * "#eggs", c)
    # test_import_replacement, test_template_tag_deep_relative, test_template_tag_url
    @test occursin("import url(\"" * h("cached/styles.css") * "\")", rd("cached/import.css"))
    @test occursin("url(\"img/" * h("cached/css/img/window.png") * "\")", rd("cached/css/window.css"))
    @test occursin("https://", rd("cached/url.css"))
    # test_css_data_uri_with_nested_url
    @test occursin("url(\"data:image/svg+xml,url(%23b) url(%23c)\")", rd("cached/data_uri_with_nested_url.css"))
    # test_css_source_map, test_css_source_map_tabs, test_css_source_map_sensitive, test_css_source_map_data_uri
    cmap = "/*# sourceMappingURL=" * h("cached/source_map.css.map") * " */"
    @test occursin(cmap, rd("cached/source_map.css")) && !occursin("source_map.css.map*/", rd("cached/source_map.css"))
    @test occursin(cmap, rd("cached/source_map_tabs.css"))
    @test occursin("/*# sOuRcEMaPpInGURL=source_map.css.map */", rd("cached/source_map_sensitive.css"))
    @test occursin("/*# sourceMappingURL=data:application/json;charset=utf8;base64,eyJ2ZXJzaW9uIjozLCJzb3VyY2VzIjpbIl9zcmMv*/", rd("cached/source_map_data_uri.css"))
    # test_js_source_map, test_js_source_map_trailing_whitespace, test_js_source_map_sensitive, test_js_source_map_data_uri
    jmap = "//# sourceMappingURL=" * h("cached/source_map.js.map")
    @test occursin(jmap, rd("cached/source_map.js")) && occursin(jmap, rd("cached/source_map_trailing_whitespace.js"))
    @test !occursin("source_map.js.map\t", rd("cached/source_map_trailing_whitespace.js"))
    @test occursin("//# sOuRcEMaPpInGURL=source_map.js.map", rd("cached/source_map_sensitive.js"))
    @test occursin("//# sourceMappingURL=data:application/json;charset=utf8;base64,eyJ2ZXJzaW9uIjozLCJzb3VyY2VzIjpbIl9zcmMv", rd("cached/source_map_data_uri.js"))
    # test_post_processing (non-ASCII CSS is processed), and the originals are kept beside the hashed copies
    @test occursin("url(\"" * h("test/window.png") * "\")", rd("test/nonascii.css")) && occursin("☃", rd("test/nonascii.css"))
    @test isfile(joinpath(root, "cached", "styles.css"))
    # test_manifest_exists, test_loaded_cache (the manifest names each file)
    @test isfile(joinpath(root, "staticfiles.json")) && length(P) == length(DSF_FILES)
    # test_import_loop: references that never settle fail collectstatic
    _, _, err, e = dsf_collect(Dict("foo.css" => "@import url(\"bar.css\")\n", "bar.css" => "@import url(\"foo.css\")\n"))
    @test e isa CommandError && occursin("Max post-process passes exceeded", e.msg) && err == "Post-processing 'bar.css, foo.css' failed!\n\n"
    # test_post_processing_failure: a reference to a missing file is an error, as Django's
    _, P2, err, e = dsf_collect(Dict("faulty.css" => "@import url(\"missing.css\");\n"))
    @test e isa CommandError && occursin("The file 'missing.css' could not be found", e.msg) && err == "Post-processing 'faulty.css' failed!\n\n"
    # (with STATICFILES_STRICT_REFERENCES = false: the reference is kept, with a warning)
    _, P2, err, e = dsf_collect(Dict("faulty.css" => "@import url(\"missing.css\");\n"); STATICFILES_STRICT_REFERENCES = false)
    @test e === nothing && haskey(P2, "faulty.css")
    # not translated: the hashes' literal values (Juango's are SHA-256), manifest_hash, custom storages'
    # read/save_manifest, file permissions, TestExtraPatternsStorage (patterns aren't pluggable in Juango), and the
    # finders/views tests (findstatic is tested in views.jl); collectstatic's options and storages are below (#531)
end

# (#531) Django's test_management collectstatic tests and test_storage's manifest options
"""A source tree and a STATIC_ROOT, and `run(args...; stdin)` running `manage.jl collectstatic args...` there: (stdout, error)."""
function dsf_project(files; root = mktempdir(), kw...)
    src = dsf_tree(files)
    run(args...; stdin = "", settings_kw...) = override_settings(; STATIC_DIRS = [src], STATIC_ROOT = root, STATIC_URL = "/static/",
                                                                 STATICFILES_FINDERS = Any[Juango.FileSystemFinder()], kw..., settings_kw...) do
        out = IOBuffer()
        e = try
            call_command("collectstatic", args...; stdout = out, stdin = stdin)
            nothing
        catch e
            e isa CommandError || rethrow()
            e
        end
        (String(take!(out)), e)
    end
    (; src, root, run)
end
const DSF_SIMPLE = Dict("test.txt" => "Can we find this file?\n", "test/file.txt" => "In STATICFILES_DIRS directory.\n",
                        "test/.hidden" => "should be ignored\n", "test/backup~" => "should be ignored\n", "test/CVS" => "should be ignored\n",
                        "test/file1.txt" => "file1\n", "test/nonascii.css" => "body { }\n", "test/subdir/file2.ignoreme" => "x\n",
                        "test/foo.ignoreme" => "x\n", "directory/a.txt" => "a\n")

@testset "django staticfiles_tests: collectstatic's options (#531)" begin
    p = dsf_project(DSF_SIMPLE)
    out, e = p.run("--noinput")                                                        # TestCollection: test_ignore / test_common_ignore_patterns
    @test e === nothing
    @test isfile(joinpath(p.root, "test", "file.txt")) && isfile(joinpath(p.root, "test.txt"))
    @test !ispath(joinpath(p.root, "test", ".hidden")) && !ispath(joinpath(p.root, "test", "backup~")) && !ispath(joinpath(p.root, "test", "CVS"))
    @test occursin("\n7 static files copied to '$(p.root)'.", out)
    out, e = p.run("--noinput")                                                        # (unmodified files are left alone)
    @test occursin("0 static files copied to '$(p.root)', 7 unmodified.", out)
    touch(joinpath(p.src, "test.txt"))
    sleep(0.01); touch(joinpath(p.src, "test.txt"))
    out, _ = p.run("--noinput", "--verbosity", "2")
    @test occursin("Copying '$(joinpath(p.src, "test.txt"))'", out) && occursin("Skipping 'test/file.txt' (not modified)", out)
    @test occursin("1 static file copied to '$(p.root)', 6 unmodified.", out)

    p = dsf_project(DSF_SIMPLE)                                                        # TestCollectionCustomIgnorePatterns / test_ignore
    p.run("--noinput", "-i", "*.ignoreme", "--ignore", "directory")
    @test !ispath(joinpath(p.root, "test", "foo.ignoreme")) && !ispath(joinpath(p.root, "test", "subdir", "file2.ignoreme"))
    @test !ispath(joinpath(p.root, "directory")) && isfile(joinpath(p.root, "test", "file1.txt"))

    p = dsf_project(DSF_SIMPLE)                                                        # TestCollectionExcludeNoDefaultIgnore
    p.run("--noinput", "--no-default-ignore")
    @test isfile(joinpath(p.root, "test", ".hidden")) && isfile(joinpath(p.root, "test", "backup~")) && isfile(joinpath(p.root, "test", "CVS"))

    p = dsf_project(DSF_SIMPLE)                                                        # TestCollectionDryRun
    out, _ = p.run("--noinput", "--dry-run")
    @test isempty(readdir(p.root)) && occursin("Pretending to copy '$(joinpath(p.src, "test.txt"))'", out)
    @test occursin("7 static files copied to", out)

    p = dsf_project(DSF_SIMPLE)                                                        # TestCollectionClear
    mkpath(joinpath(p.root, "cleared")); write(joinpath(p.root, "cleared", "cleared.txt"), "x")
    out, _ = p.run("--noinput", "--clear")
    @test !ispath(joinpath(p.root, "cleared", "cleared.txt")) && isfile(joinpath(p.root, "test.txt"))   # test_cleared_not_found
    @test occursin("1 static file deleted, 7 static files copied", out)
    p2 = dsf_project(DSF_SIMPLE; root = joinpath(mktempdir(), "missing"))               # test_dir_not_exists
    _, e = p2.run("--noinput", "--clear")
    @test e === nothing && isfile(joinpath(p2.root, "test.txt"))

    p = dsf_project(DSF_SIMPLE)                                                        # TestCollectionNoPostProcess
    _, e = p.run("--noinput", "--no-post-process"; STATICFILES_STORAGE = :manifest)
    @test e === nothing && !isfile(joinpath(p.root, "staticfiles.json"))
    _, e = p.run("--noinput"; STATICFILES_STORAGE = :manifest)
    @test isfile(joinpath(p.root, "staticfiles.json"))

    p = dsf_project(DSF_SIMPLE)                                                        # TestCollectionLinks
    out, _ = p.run("--noinput", "--link")
    l = joinpath(p.root, "test", "file.txt")
    @test islink(l) && readlink(l) == joinpath(p.src, "test", "file.txt")                # test_links_created
    @test occursin("7 static files symlinked to", out)
    out, _ = p.run("--noinput")                                                        # test_symlinks_and_files_replaced
    @test isfile(l) && !islink(l) && occursin("7 static files copied", out)
    p.run("--noinput", "--link")
    @test islink(l)
    write(joinpath(p.root, "broken.txt"), ""); rm(joinpath(p.root, "broken.txt"))
    symlink(joinpath(p.src, "nowhere.txt"), joinpath(p.root, "broken.txt"))
    p.run("--noinput", "--link", "--clear")                                            # test_clear_broken_symlink
    @test !islink(joinpath(p.root, "broken.txt"))
    _, e = p.run("--noinput", "--link"; STORAGES = Dict("staticfiles" => Dict(:BACKEND => Juango.InMemoryStorage())))   # test_no_remote_link
    @test e isa CommandError && e.msg == "Can't symlink to a remote destination."

    # TestInteractiveMessages
    p = dsf_project(DSF_SIMPLE)
    out, e = p.run(; stdin = "yes\n")                                                  # test_no_warning_for_empty_staticdir
    @test e === nothing && !occursin("This will overwrite existing files!", out) && occursin("static files copied", out)
    out, e = p.run(; stdin = "yes\n")                                                  # test_warning_when_overwriting_files_in_staticdir
    @test occursin("You have requested to collect static files at the destination\nlocation as specified in your settings:\n\n    $(p.root)\n\n", out)
    @test occursin("This will overwrite existing files!", out) && occursin("Type 'yes' to continue, or 'no' to cancel: ", out)
    out, e = p.run("--clear"; stdin = "yes\n")                                         # test_warning_when_clearing_staticdir
    @test occursin("This will DELETE ALL FILES in this location!", out)
    out, e = p.run(; stdin = "no\n")                                                   # test_cancelled
    @test e isa CommandError && e.msg == "Collecting static files cancelled."
    out, e = p.run("--dry-run"; stdin = "yes\n")
    @test occursin("You have activated the --dry-run option so no files will be modified.", out)
    p2 = dsf_project(DSF_SIMPLE; root = joinpath(mktempdir(), "missing"))               # test_no_warning_when_staticdir_does_not_exist
    out, e = p2.run(; stdin = "")
    @test e === nothing && !occursin("This will", out)

    # STATIC_DIRS prefixes (Django's STATICFILES_DIRS ("prefix", path))
    src = dsf_tree(Dict("test.txt" => "prefixed\n"))
    root = mktempdir()
    override_settings(STATIC_DIRS = [("prefix", src)], STATIC_ROOT = root, STATICFILES_FINDERS = Any[Juango.FileSystemFinder()]) do
        @test Juango.collectstatic() == 1 && read(joinpath(root, "prefix", "test.txt"), String) == "prefixed\n"
        @test Juango.find_static_file("prefix/test.txt") == joinpath(src, "test.txt") && Juango.find_static_file("test.txt") === nothing
        @test Juango.static_dirs() == [src]
    end
    # a file found twice: the first wins, the second is "skipped due to conflict"
    a, b, root = dsf_tree(Dict("x.txt" => "a")), dsf_tree(Dict("x.txt" => "b")), mktempdir()
    override_settings(STATIC_DIRS = [a, b], STATIC_ROOT = root, STATICFILES_FINDERS = Any[Juango.FileSystemFinder()]) do
        r = Juango.collectstatic_run(; verbosity = 0)
        @test r.skipped == ["x.txt"] && read(joinpath(root, "x.txt"), String) == "a" && endswith(r.summary, ", 1 skipped due to conflict.")
    end
end

const DSF_JS = Dict(
    "absolute_root.js" => "const rootConst = \"root\";\n",
    "nested/js/nested.js" => "export default null;\n",
    "cached/module_test.js" => "export const testConst = \"test\";\nexport const firstConst = \"first\";\n",
    "cached/module.js" => """// Static imports.
import rootConst from "/static/absolute_root.js";
import testConst from "./module_test.js";
import * as NewModule from "./module_test.js";
import*as m from "./module_test.js";
import { testConst as alias } from "./module_test.js";
import { firstConst, secondConst } from "./module_test.js";
import {
    firstVar1 as firstVarAlias,
    \$second_var_2 as secondVarAlias
} from "./module_test.js";
import relativeModule from "../nested/js/nested.js";
const dynamicModule = import("./module_test.js");
export * from "./module_test.js";
export { testConst } from "./module_test.js";
/* export * from "./module_test_missing.js"; */
// import testConst from "./module_test_missing.js";
const msg = 'import { foo } from "./module_test_missing.js";';
const tmpl = `import { baz } from "./module_test_missing.js";`;
export { testConst };
import { firstConst } from "./module_test.js";
import '../nested/js/nested.js';
/**
 * import { something } from "./module_test_missing.js";
 */
import rootConst from "@vendor/package";
const buildModule = import("@vendor/package");
""")

@testset "django staticfiles_tests: the manifest's options and remote storages (#531)" begin
    # TestCollectionJSModuleImportAggregationManifestStorage: test_module_import
    opts(o...) = Dict("staticfiles" => Dict(:BACKEND => :manifest, :OPTIONS => Dict(o...)))
    root, P, _, e = dsf_collect(DSF_JS; STORAGES = opts(:support_js_module_import_aggregation => true))
    @test e === nothing
    js = read(joinpath(root, P["cached/module.js"]), String)
    mt, nested, ar = basename(P["cached/module_test.js"]), P["nested/js/nested.js"], P["absolute_root.js"]
    for line in ["import testConst from \"./$mt\";", "import relativeModule from \"../$nested\";",
                 "import { firstConst, secondConst } from \"./$mt\";", "import rootConst from \"/static/$ar\";",
                 "const dynamicModule = import(\"./$mt\");", "import * as NewModule from \"./$mt\";", "import*as m from \"./$mt\";",
                 "import { testConst as alias } from \"./$mt\";", "export * from \"./$mt\";", "export { testConst } from \"./$mt\";",
                 "/* export * from \"./module_test_missing.js\"; */", "// import testConst from \"./module_test_missing.js\";",
                 "const msg = 'import { foo } from \"./module_test_missing.js\";';", "export { testConst };",
                 "import { firstConst } from \"./$mt\";", "import\"../$nested\";", "import rootConst from \"@vendor/package\";",
                 "const buildModule = import(\"@vendor/package\");"]
        @test occursin(line, js)
    end
    @test occursin("\$second_var_2 as secondVarAlias\n} from \"./$mt\";", js)
    root, P, _, e = dsf_collect(DSF_JS)                                                 # (off by default, as Django's)
    @test e === nothing && occursin("import testConst from \"./module_test.js\";", read(joinpath(root, P["cached/module.js"]), String))

    # test_intermediate_files: none by default; keep_intermediate_files keeps the earlier passes' names
    files = Dict("a.css" => "@import url(\"b.css\");\n", "b.css" => "@import url(\"c.css\");\n", "c.css" => "body {}\n")
    root, P, _, _ = dsf_collect(files)
    @test count(n -> endswith(n, ".css"), readdir(root)) == 6
    root, P, _, _ = dsf_collect(files; STORAGES = opts(:keep_intermediate_files => true))
    @test count(n -> endswith(n, ".css"), readdir(root)) > 6

    # manifest_name; test_missing_entry (manifest_strict)
    root, P, _, _ = dsf_collect(Dict("cached/styles.css" => "body {}\n"); STORAGES = opts(:manifest_name => "mymanifest.json"))
    @test isfile(joinpath(root, "mymanifest.json")) && !isfile(joinpath(root, "staticfiles.json"))
    root, P, _, _ = dsf_collect(Dict("cached/styles.css" => "body {}\n"))
    override_settings(STATIC_ROOT = root, DEBUG = false, STORAGES = opts()) do
        e = try Juango.static_url("cached/missing.css") catch e; e end
        @test e isa Juango.ImproperlyConfigured && e.msg == "Missing staticfiles manifest entry for 'cached/missing.css'"
    end
    override_settings(STATIC_ROOT = root, DEBUG = false, STORAGES = opts(:manifest_strict => false)) do
        e = try Juango.static_url("cached/missing.css") catch e; e end
        @test e isa ArgumentError && startswith(e.msg, "The file 'cached/missing.css' could not be found with ")
        write(joinpath(root, "cached", "missing.css"), "Found")
        @test Juango.static_url("cached/missing.css") == "/static/" * Juango.hashed_name("cached/missing.css", codeunits("Found"))
    end

    # a remote static storage (django-storages' S3StaticStorage/S3ManifestStaticStorage; an InMemoryStorage here): the
    # files are saved through the storage, the hashed ones and the manifest too, and {% static %} gives the storage's URLs
    mem = Juango.InMemoryStorage(; base_url = "https://cdn.example.com/static/")
    src = dsf_tree(Dict("css/site.css" => "body { background: url(\"../img/logo.png\") }\n", "img/logo.png" => "PNG", ".hidden" => "x"))
    remote = Dict("staticfiles" => Dict(:BACKEND => mem, :OPTIONS => Dict(:manifest => true)))
    override_settings(STATIC_DIRS = [src], STATICFILES_FINDERS = Any[Juango.FileSystemFinder()], STORAGES = remote, STATIC_ROOT = "") do
        r = Juango.collectstatic_run(; verbosity = 0)
        @test sort(r.modified) == ["css/site.css", "img/logo.png"] && r.destination === nothing
        @test r.summary == "2 static files copied, 2 post-processed."
        @test Juango.exists(mem, "staticfiles.json") && Juango.exists(mem, "img/logo.png") && !Juango.exists(mem, ".hidden")
        paths = Juango.JSON.parse(String(read(mem, "staticfiles.json")))["paths"]
        @test Juango.exists(mem, paths["img/logo.png"]) && occursin(basename(paths["img/logo.png"]), String(read(mem, paths["css/site.css"])))
        @test Juango.collectstatic() == 2                                              # (unmodified now)
        @test sort(Juango.collectstatic_run(; verbosity = 0).unmodified) == ["css/site.css", "img/logo.png"]
        override_settings(DEBUG = false) do
            @test Juango.static_url("img/logo.png") == "https://cdn.example.com/static/" * paths["img/logo.png"]
        end
        @test Juango.static_url("img/logo.png?v=1") == "https://cdn.example.com/static/img/logo.png?v=1"
        Juango.collectstatic(; clear = true)
        @test Juango.exists(mem, "img/logo.png")
        r = Juango.collectstatic_run(; verbosity = 0, clear = true, dry_run = true)
        @test length(r.deleted) >= 3 && Juango.exists(mem, "img/logo.png")
    end
    # manifest_storage: the manifest in a storage of its own
    ms, root = Juango.InMemoryStorage(), mktempdir()
    src = dsf_tree(Dict("a.txt" => "A"))
    override_settings(STATIC_DIRS = [src], STATIC_ROOT = root, STATICFILES_FINDERS = Any[Juango.FileSystemFinder()],
                      STORAGES = opts(:manifest_storage => ms)) do
        Juango.collectstatic()
        @test Juango.exists(ms, "staticfiles.json") && !isfile(joinpath(root, "staticfiles.json"))
        override_settings(DEBUG = false) do
            @test occursin(r"^/static/a\.[0-9a-f]{12}\.txt$", Juango.static_url("a.txt"))
        end
    end
    # :s3_manifest makes an S3Storage (its options are the storage's; the manifest's are taken out)
    s3 = Juango.make_storage("staticfiles", Dict(:BACKEND => :s3_manifest, :OPTIONS => Dict(:bucket_name => "b", :access_key => "k",
                                                 :secret_key => "s", :manifest_strict => false)))
    @test s3 isa Juango.S3Storage
    @test_throws Juango.ImproperlyConfigured Juango.make_storage("default", Dict(:BACKEND => :s3_manifest))
end
