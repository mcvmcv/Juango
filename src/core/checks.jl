# System checks -----------------------------------------------------------------------------------------
#
#     Juango.register_check!(tags = [:models]) do
#         isempty(objects(Plan)) ? [Juango.CheckMessage(:warning, "No plans yet."; id = "billing.W001",
#                                                       hint = "Create one in the admin.")] : []
#     end
#     configure!(SILENCED_SYSTEM_CHECKS = ["billing.W001"])
#
# `manage.jl check` runs every registered check (`--deploy` adds the deployment ones, `--tag
# security` picks tags), and `runserver` reports problems when it starts. A check returns
# CheckMessages (or plain strings, taken as warnings); Juango's own have Django's ids where Django
# has the same check (security.W004 for HSTS, ...).

"""
    CheckMessage(level, msg; id = "", hint = nothing)

One problem a system check found. `level` is `:critical`, `:error`, `:warning`, `:info` or `:debug`;
`id` (like `"billing.W001"`) is what `SILENCED_SYSTEM_CHECKS` names.
"""
struct CheckMessage
    level::Symbol
    msg::String
    id::String
    hint::Union{Nothing,String}
end
function CheckMessage(level::Symbol, msg::AbstractString; id = "", hint = nothing)
    level in (:debug, :info, :warning, :error, :critical) ||
        throw(ArgumentError("The first argument should be level: :debug, :info, :warning, :error or :critical, not :$level."))
    CheckMessage(level, String(msg), String(id), hint === nothing ? nothing : String(hint))
end
Base.show(io::IO, m::CheckMessage) =
    print(io, isempty(m.id) ? "" : "($(m.id)) ", m.msg, m.hint === nothing ? "" : "\n\tHINT: " * m.hint)
is_serious(m::CheckMessage) = m.level in (:error, :critical)

const CHECKS = Vector{Tuple{Any,Vector{Symbol},Bool}}()    # (function, tags, deploy only)

"""
    register_check!(f; tags = Symbol[], deploy = false)

Add a system check: `f()` returns a vector of `CheckMessage`s (or strings). `deploy = true` runs it
only with `check --deploy`. Returns `f`, so it works with `do` blocks.
"""
function register_check!(f; tags = Symbol[], deploy::Bool = false)
    push!(CHECKS, (f, Symbol[Symbol(t) for t in tags], deploy))
    f
end

"The app labels `run_checks(; app_labels)` is checking (Django's `app_configs`), or nothing for every app."
const CHECK_APP_LABELS = Base.ScopedValues.ScopedValue{Union{Nothing,Set{String}}}(nothing)
"""
    in_checked_apps(T) -> Bool

Whether a model's app is one the checks being run look at: every app, or those `run_checks(; app_labels)` (`manage.jl
check shop blog`) names. A check of models should skip the others, as Django's checks do with `app_configs`.
"""
in_checked_apps(@nospecialize(T)) = (labels = CHECK_APP_LABELS[]; labels === nothing || modelmeta(T).app in labels)
"The models a check of models looks at (see `in_checked_apps`)."
checked_models() = Type[T for T in MODEL_LIST if in_checked_apps(T)]

"""
    run_checks(; tags = nothing, deploy = false, include_silenced = false, app_labels = nothing) -> Vector{CheckMessage}

Run the registered checks (those with one of `tags`, if given), leaving out the ids in
`SILENCED_SYSTEM_CHECKS`. With `app_labels` (Django's `check app_label ...`), the checks of models look at those
apps' models only (`in_checked_apps`); the other checks run as they always do. An unknown label is an error.
"""
function run_checks(; tags = nothing, deploy::Bool = false, include_silenced::Bool = false, app_labels = nothing)
    if app_labels !== nothing
        labels = Set{String}(string(l) for l in (app_labels isa Union{AbstractString,Symbol} ? [app_labels] : app_labels))
        known = Set{String}(a.label for a in installed_apps())
        union!(known, (modelmeta(T).app for T in MODEL_LIST))
        for l in sort!(collect(labels))
            l in known || throw(ArgumentError("No installed app with label '$l'."))
        end
        return Base.ScopedValues.with(() -> run_checks(; tags, deploy, include_silenced), CHECK_APP_LABELS => labels)
    end
    silenced = Set(String[string(x) for x in get(settings, :SILENCED_SYSTEM_CHECKS, String[])])
    out = CheckMessage[]
    for (f, ts, dep) in CHECKS
        dep && !deploy && continue
        tags === nothing || any(in(ts), Symbol.(tags isa Union{Symbol,AbstractString} ? [tags] : tags)) || continue
        msgs = try
            f()
        catch e
            [CheckMessage(:error, "A system check failed: " * sprint(showerror, e); id = "juango.E000")]
        end
        for m in msgs
            m = m isa CheckMessage ? m : CheckMessage(:warning, string(m))
            (include_silenced || !(m.id in silenced)) && push!(out, m)
        end
    end
    out
end
