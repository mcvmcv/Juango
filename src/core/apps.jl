# Applications ---------------------------------------------------------------------------------------------
#
# An app bundles models, views, URLs, templates, static files, translations, migrations and
# management commands, and a project installs it as a unit:
#
#     module Blog                                   # blog/Blog.jl, made by `manage.jl startapp blog`
#     using Juango
#     const APP = App("blog"; mod = @__MODULE__, path = @__DIR__, ready = () -> connect!(post_save, ...))
#     include("models.jl"); include("views.jl"); include("urls.jl"); include("admin.jl")
#     end
#
#     configure!(INSTALLED_APPS = ["juango.admin", "juango.auth", "juango.contenttypes",
#                                  "juango.sessions", "juango.messages", Blog.APP], ...)
#     urlpatterns = [path("blog/", include_urls(Blog.APP)), ...]
#
# Models defined in an app's module get its label (`blog.Post`), and with it migrations in
# `blog/migrations/`, content types and permission names. With APP_DIRS (the default) each app's
# `templates/`, `static/` and `locale/` directories are searched after the project's own.

"""
    App(label; mod=nothing, path=nothing, verbose_name, ready=nothing, urls=nothing,
        commands=Dict(), requires=String[], name=label, settings=())

An installable application. `path` is its directory (holding `templates/`, `static/`,
`locale/`, `migrations/`); `mod` the module its models are defined in; `ready()` runs once,
when the app is installed (connect signals there); `urls` are patterns for
`include_urls(app)`; `commands` maps names to `(help, args -> ...)` for `manage.jl`;
`requires` lists apps that must be installed too; `settings` declares the app's own settings,
as `name => default` pairs (a Dict) or bare names, so the settings check knows them and
`settings.NAME` reads the default until the project sets it (see `declare_settings!`).
"""
mutable struct App
    label::String
    name::String
    verbose_name::String
    mod::Union{Nothing,Module}
    path::Union{Nothing,String}
    ready::Any
    urls::Any
    commands::Dict{String,Tuple{String,Function}}
    requires::Vector{String}
    is_ready::Bool
    default_auto_field::Any     # nothing (settings.DEFAULT_AUTO_FIELD), or :AutoField / :BigAutoField / :SmallAutoField
    settings::Vector{Any}       # its declared settings (names, or name => default), declared again by register_package!
end

"Every app defined so far, by label (INSTALLED_APPS may name them by label or name)."
const APP_DEFS = Dict{String,App}()
"Modules whose models belong to an app."
const MODULE_APPS = IdDict{Module,String}()

function App(label::AbstractString; mod = nothing, path = nothing, verbose_name = nothing, ready = nothing, urls = nothing,
             commands = Dict{String,Tuple{String,Function}}(), requires = String[], name = label, default_auto_field = nothing,
             settings = ())
    occursin(r"^[A-Za-z_][A-Za-z0-9_]*$", label) || throw(ImproperlyConfigured("app label '$label' must be a valid identifier"))
    cmds = Dict{String,Tuple{String,Function}}(string(k) => (string(v[1]), v[2]) for (k, v) in commands)
    a = App(String(label), String(name), something(verbose_name, titlecase(replace(String(label), "_" => " "))),
            mod, path === nothing ? nothing : abspath(string(path)), ready, urls, cmds, String[string(r) for r in requires], false,
            default_auto_field, Any[s isa Pair ? s : Symbol(s) for s in (settings isa AbstractDict ? pairs(settings) : settings)])
    add_app!(a)
end
add_app!(a::App) = (APP_DEFS[a.label] = a; declare_settings!(a.settings...); a.mod === nothing || (MODULE_APPS[a.mod] = a.label); a)

# --- apps and models in a precompiled package ----------------------------------------------------------------
#
#     module Blog                                  # a package: Blog/src/Blog.jl
#     using Juango
#     const APP = App("blog"; mod = @__MODULE__, path = pkgdir(@__MODULE__))
#     @model struct Post ... end
#     __init__() = Juango.register_package!(@__MODULE__)
#     end
#
# While a package precompiles, its App and @model register themselves in Juango's registries, and Julia
# keeps none of the changes a package makes to another module's globals. So @model also records its
# definition in the package's own module, and register_package! (from the package's __init__) puts its
# apps and models back. (Signals, commands and admin registrations belong in the App's `ready`.)

"The name of the list a package's models are recorded in, in the package's module."
const PACKAGE_RECORD = Symbol("#juango_registrations")

is_juango_module(m::Module) = (m === @__MODULE__) || (parentmodule(m) !== m && is_juango_module(parentmodule(m)))

"(tests: record as if precompiling)"
const RECORD_ALWAYS = Ref(false)

"Record a definition (`(:model, T, fields, meta)`, `(:abstract, ...)`) in `mod`, if a package is precompiling it."
function record_for_package!(mod::Module, r)
    ccall(:jl_generating_output, Cint, ()) == 1 || RECORD_ALWAYS[] || return nothing
    is_juango_module(mod) && return nothing
    v = isdefined(mod, PACKAGE_RECORD) ? getfield(mod, PACKAGE_RECORD) : Core.eval(mod, :(const $PACKAGE_RECORD = Any[]))
    push!(v, r)
    nothing
end

"""
    __init__() = Juango.register_package!(@__MODULE__)

Register a precompiled package's apps (its module's `App` constants) and the models it defines with
`@model` and `@abstract_model` again when it loads: Julia doesn't keep what precompiling the package
put in Juango's registries. Models already registered are left alone.
"""
function register_package!(mod::Module)
    for n in names(mod; all = true)
        isdefined(mod, n) || continue
        a = getfield(mod, n)
        a isa App || continue
        a.is_ready = false
        add_app!(a)
    end
    isdefined(mod, PACKAGE_RECORD) || return nothing
    for r in getfield(mod, PACKAGE_RECORD)
        if r[1] === :abstract
            ABSTRACT_MODELS[r[2]] = (r[3], r[4])
        elseif r[1] === :model
            haskey(MODEL_REGISTRY, r[2]) || register_model!(r[2], r[3], r[4])
        elseif r[1] === :meta_options
            union!(MODEL_META_OPTIONS, r[2])
        else
            h = get(PACKAGE_RECORD_HANDLERS, r[1], nothing)
            h === nothing || h(r)
        end
    end
    nothing
end

"""
What `register_package!` does with a recorded registration of another kind (`(kind, ...)`, recorded with
`record_for_package!` by a package such as JuangoCMS: `register_setting` at a setting model's definition): `kind => r -> ...`,
set from the recording package's `__init__`.
"""
const PACKAGE_RECORD_HANDLERS = Dict{Symbol,Function}()
Base.show(io::IO, a::App) = print(io, "<App: ", a.label, ">")

# Juango's own apps. Each owns its models (auth.User, sessions.SessionRecord, ...) and their
# migrations (src/migrations/<label>/); an app left out of INSTALLED_APPS gets no tables,
# URLs or commands.
const ADMIN_APP = App("admin"; name = "juango.admin", verbose_name = "Administration", requires = ["auth", "contenttypes", "sessions", "messages"])
const AUTH_APP = App("auth"; name = "juango.auth", verbose_name = "Authentication and Authorization", requires = ["contenttypes"])
const CONTENTTYPES_APP = App("contenttypes"; name = "juango.contenttypes", verbose_name = "Content Types")
const SESSIONS_APP = App("sessions"; name = "juango.sessions", verbose_name = "Sessions")
const MESSAGES_APP = App("messages"; name = "juango.messages", verbose_name = "Messages")
const BUILTIN_APPS = (ADMIN_APP, AUTH_APP, CONTENTTYPES_APP, SESSIONS_APP, MESSAGES_APP)
default_installed_apps() = Any["juango.admin", "juango.auth", "juango.contenttypes", "juango.sessions", "juango.messages"]

"Labels of Juango's own apps (flatpages, sites and redirects are defined in their own files)."
const BUILTIN_LABELS = ("admin", "auth", "contenttypes", "sessions", "messages", "flatpages", "sites", "redirects", "tasks", "guardian", "axes", "otp", "taggit", "socialaccount")

"""
Labels of a package's optional apps whose models, like those of Juango's own apps, take part only while the
app is installed (JuangoCMS's "cmsredirects": its foreign key to pages mustn't make page deletion look for a
table that was never made). A package `push!`es its labels from `__init__`.
"""
const INSTALL_GATED_LABELS = Set{String}()

"""
Whether a model takes part in migrations, content types, permissions and deletion cascades: models of
Juango's own apps (and of `INSTALL_GATED_LABELS`) only while their app is installed; every other model always.
"""
model_in_use(T) = (a = modelmeta(T).app; (!(a in BUILTIN_LABELS || a in INSTALL_GATED_LABELS) || is_installed(a)) && !is_swapped(T) && !swapped_through(T))
"The join model of a swapped user model's many-to-many fields."
swapped_through(T) = T <: AutoThrough && any(f -> f.kind === :fk && is_swapped(related_model(f)), modelmeta(T).fields)

const INSTALLED = Ref{Union{Nothing,Vector{App}}}(nothing)
const APPS_LOCK = ReentrantLock()
push!(SETTINGS_CHANGED_HOOKS, () -> lock(() -> (INSTALLED[] = nothing), APPS_LOCK))

function resolve_app(x)
    x isa App && return x
    if x isa Module
        for a in values(APP_DEFS)
            a.mod === x && return a
        end
        isdefined(x, :APP) && getfield(x, :APP) isa App && return getfield(x, :APP)
        dir = pkgdir(x)
        dir === nothing && throw(ImproperlyConfigured("module $x has no `const APP = App(...)`; define one to install it"))
        return App(lowercase(string(nameof(x))); mod = x, path = dir, name = string(nameof(x)))
    end
    s = string(x)
    haskey(APP_DEFS, s) && return APP_DEFS[s]
    for a in values(APP_DEFS)
        a.name == s && return a
    end
    throw(ImproperlyConfigured("INSTALLED_APPS: no app named '$s' (define it with App(\"$s\"; ...) first)"))
end

"""
    installed_apps() -> Vector{App}

The apps in INSTALLED_APPS, in order. Their `ready` hooks have run.
"""
function installed_apps()
    apps = INSTALLED[]
    apps === nothing || return apps
    apps = lock(APPS_LOCK) do
        INSTALLED[] === nothing || return INSTALLED[]
        list = App[resolve_app(x) for x in get(settings, :INSTALLED_APPS, default_installed_apps())]
        seen = Set{String}()
        for a in list
            a.label in seen && throw(ImproperlyConfigured("INSTALLED_APPS: the label '$(a.label)' is used twice"))
            push!(seen, a.label)
        end
        INSTALLED[] = list
    end
    for a in apps
        if !a.is_ready
            a.is_ready = true
            a.ready === nothing || a.ready()
        end
    end
    apps
end

"Whether an app (by label, name, `App` or module) is installed."
function is_installed(x)
    a = try
        resolve_app(x)
    catch
        return false
    end
    any(b -> b === a, installed_apps())
end

"The installed app with this label (or name)."
function get_app(x)
    a = resolve_app(x)
    any(b -> b === a, installed_apps()) || throw(ImproperlyConfigured("app '$(a.label)' is not in INSTALLED_APPS"))
    a
end

"Throw unless the app is installed: for features of an optional app."
require_app(label, feature) = is_installed(label) ||
    throw(ImproperlyConfigured("$feature needs \"juango.$label\" in INSTALLED_APPS"))

"The app label for models defined in `m` (or a module inside it), if it belongs to an app."
function module_app_label(m::Module)
    while true
        haskey(MODULE_APPS, m) && return MODULE_APPS[m]
        p = parentmodule(m)
        p === m && return nothing
        m = p
    end
end

app_dir(a::App, sub) = a.path === nothing ? nothing : (d = joinpath(a.path, sub); isdir(d) ? d : nothing)
app_dirs(sub) = get(settings, :APP_DIRS, true) ? String[d for d in (app_dir(a, sub) for a in installed_apps()) if d !== nothing] : String[]

# --- static file finders (STATICFILES_FINDERS) ------------------------------------------------------------
#
# Where `{% static %}` files are looked up (by runserver, findstatic and collectstatic), as Django's
# finders: STATICFILES_FINDERS lists them, in order, the first match wins. The default is
# [FileSystemFinder(), AppDirectoriesFinder()]. A finder of your own subtypes `StaticFinder` and
# defines `find_static(finder, path) -> Vector{String}` (absolute paths of the matches) and
# `list_static(finder) -> [(relative path, absolute path), ...]`, or just `finder_dirs(finder)`
# for files in directories.

abstract type StaticFinder end
"The files in STATIC_DIRS."
struct FileSystemFinder <: StaticFinder end
"The files in each installed app's `static/` folder, then Juango's own (htmx, live.js)."
struct AppDirectoriesFinder <: StaticFinder end
finder_dirs(::FileSystemFinder) = String[d for (_, d) in static_dir_entries()]
"""
STATIC_DIRS as (prefix, absolute directory) pairs: an entry is a directory, or `(prefix, directory)` (Django's
STATICFILES_DIRS prefixes: the files are found and collected under `prefix/`); the prefix is `""` for none.
"""
static_dir_entries() = Tuple{String,String}[d isa Union{Tuple,Pair} ? (String(strip(string(first(d)), '/')), abspath(string(last(d)))) : ("", abspath(string(d)))
                                            for d in settings.STATIC_DIRS]
function find_static(::FileSystemFinder, path)
    out = String[]
    for (prefix, d) in static_dir_entries()
        rel = String(path)
        if !isempty(prefix)
            startswith(rel, prefix * "/") || continue
            rel = rel[ncodeunits(prefix)+2:end]
        end
        root = normpath(d)
        p = normpath(joinpath(root, rel))
        within(root, p) && isfile(p) && push!(out, p)
    end
    out
end
function list_static(::FileSystemFinder; all_files::Bool = false)
    out = Tuple{String,String}[]
    for (prefix, d) in static_dir_entries(), (rel, p) in dir_static_files(d; all_files)
        push!(out, (isempty(prefix) ? rel : prefix * "/" * rel, p))
    end
    out
end
finder_dirs(::AppDirectoriesFinder) = vcat(app_dirs("static"), [joinpath(ASSETS_DIR, "static")])
finder_dirs(::StaticFinder) = String[]

"The absolute paths where `finder` has the static file `path` (not outside its directories). (`path` is untyped so a finder of your own can define `find_static(::MyFinder, path)` without ambiguity.)"
function find_static(f::StaticFinder, path)
    out = String[]
    for d in finder_dirs(f)
        root = normpath(abspath(d))
        p = normpath(joinpath(root, path))
        within(root, p) && isfile(p) && push!(out, p)
    end
    out
end
"""Every static file `finder` has, as (path relative to its directory, absolute path); `.gitkeep`s are left out unless
`all_files` (collectstatic's `use_default_ignore_patterns = false`)."""
list_static(f::StaticFinder; all_files::Bool = false) = Tuple{String,String}[x for d in finder_dirs(f) for x in dir_static_files(d; all_files)]
function dir_static_files(d; all_files::Bool = false)
    out = Tuple{String,String}[]
    isdir(d) || return out
    for (dir, _, fs) in walkdir(d), name in fs
        !all_files && name == ".gitkeep" && continue
        p = joinpath(dir, name)
        push!(out, (replace(relpath(p, d), '\\' => '/'), p))
    end
    out
end

"The finders of STATICFILES_FINDERS (default: STATIC_DIRS, then the apps' static folders)."
static_finders() = something(get(settings, :STATICFILES_FINDERS, nothing), Any[FileSystemFinder(), AppDirectoriesFinder()])

"The first match of a static file across the finders, or nothing."
function find_static_file(path::AbstractString)
    for f in static_finders()
        m = find_static(f, path)
        isempty(m) || return first(m)
    end
    nothing
end

"Static directories of the directory-based finders: STATIC_DIRS, then each installed app's `static/`, then Juango's own (htmx)."
static_dirs() = vcat(String[d for f in static_finders() for d in finder_dirs(f)])
app_locale_dirs() = app_dirs("locale")

"Management commands: Juango's own, plus those of installed apps (an app's replaces Juango's; of two apps with one, the first in INSTALLED_APPS wins, as Django's)."
function all_commands()
    cmds = copy(COMMANDS)
    for a in reverse(installed_apps())
        merge!(cmds, a.commands)
    end
    cmds
end

"Include an app's URL patterns, namespaced by its label: `path(\"blog/\", include_urls(Blog.APP))`."
function include_urls(a::App; namespace = a.label)
    a.urls === nothing && throw(ImproperlyConfigured("app '$(a.label)' has no urls"))
    include_urls(a.urls isa Function ? a.urls() : a.urls; namespace = namespace)
end

"Problems with INSTALLED_APPS: missing requirements, middleware whose app is not installed."
function app_issues()
    issues = String[]
    apps = try
        installed_apps()
    catch e
        return [sprint(showerror, e)]
    end
    labels = Set(a.label for a in apps)
    for a in apps, r in a.requires
        r in labels || push!(issues, "App '$(a.label)' requires '$r' in INSTALLED_APPS.")
    end
    for (mw, app) in MIDDLEWARE_APPS
        any(m -> m === mw, settings.MIDDLEWARE) && !(app in labels) &&
            push!(issues, "$(nameof(mw)) is in MIDDLEWARE but \"juango.$app\" is not in INSTALLED_APPS.")
    end
    for a in apps
        a.path === nothing || isdir(a.path) || push!(issues, "App '$(a.label)': directory '$(a.path)' does not exist.")
    end
    issues
end
"Middleware => the app it needs (filled in where the middleware are defined)."
const MIDDLEWARE_APPS = Pair{Any,String}[]

# --- models by app ---------------------------------------------------------------------------------------

"`\"app.Model\"`, e.g. `\"blog.Post\"` (Juango's own models are `juango.User` etc.)."
model_label(T::Type) = modelmeta(T).app * "." * modelmeta(T).name
model_label(obj) = model_label(typeof(obj))

"The model registered under `\"app.Model\"` (the model name is case-insensitive)."
function get_model(label::AbstractString)
    app, _, name = rpartition(label, '.')
    for T in all_models()
        m = modelmeta(T)
        (m.app == app && lowercase(m.name) == lowercase(name)) && return T
    end
    throw(ImproperlyConfigured("no model '$label'"))
end
rpartition(s, c) = rpartition(String(s), c)
rpartition(s::String, c) = (i = findlast(c, s); i === nothing ? ("", "", s) : (s[1:prevind(s, i)], string(c), s[nextind(s, i):end]))

"The models of an app (by label or `App`)."
app_models(a::App) = app_models(a.label)
app_models(label::AbstractString) = Type[T for T in all_models() if modelmeta(T).app == label]
