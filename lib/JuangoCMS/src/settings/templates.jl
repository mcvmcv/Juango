# Settings in templates (Wagtail's settings context processor and wagtailsettings_tags): with `cp_cms_settings` in
# `CONTEXT_PROCESSORS`, `{{ settings.app_label.ModelName.field }}` reads the setting of the request's site (model names
# in any case), each looked up once per request. Without the context processor, `{% load cms_settings_tags %}` and
# `{% get_settings %}` (or `{% get_settings use_default_site=True as site_settings %}`) put it in the context.

"""
`settings.app_label` in a template (Wagtail's SettingProxy): the app's settings, for the request (or site) it was made
for.
"""
struct SettingProxy
    request_or_site::Any
    apps::Dict{String,Any}
end
SettingProxy(request_or_site) = SettingProxy(request_or_site, Dict{String,Any}())

"`settings.app_label.ModelName` (Wagtail's SettingModuleProxy): a setting's object, looked up once, by model name in any case."
struct SettingModuleProxy
    request_or_site::Any
    app_label::String
    models::Dict{String,Any}
end
Base.show(io::IO, p::SettingModuleProxy) = print(io, "SettingModuleProxy(", p.app_label, ")")

Juango.tattr(p::SettingProxy, ::Val{S}) where {S} =
    get!(() -> SettingModuleProxy(p.request_or_site, string(S), Dict{String,Any}()), p.apps, string(S))
function Juango.tattr(p::SettingModuleProxy, ::Val{S}) where {S}
    n = lowercase(string(S))
    get!(() -> setting_for_proxy(p, n), p.models, n)
end

"The object of the setting `app_label.model_name` for the proxy's request or site (Wagtail's `get_setting`)."
function setting_for_proxy(p::SettingModuleProxy, model_name::AbstractString)
    T = setting_model_by_natural_key(p.app_label, model_name)
    T === nothing && error("Could not find model matching `$(p.app_label).$(model_name)`.")
    is_generic_setting(T) && return load_setting(T, p.request_or_site)
    p.request_or_site === nothing && error("Site-specific settings cannot be identified because `request` is not available " *
                                           "in the context and `use_default_site` is False.")
    p.request_or_site isa Site ? for_site(T, p.request_or_site) : for_request(T, p.request_or_site)
end

"""
    cp_cms_settings(req) -> Dict

The settings' context processor (Wagtail's `wagtail.contrib.settings.context_processors.settings`): `settings` in
templates rendered with a request. Add it to `CONTEXT_PROCESSORS`.
"""
cp_cms_settings(req) = Dict{String,Any}("settings" => SettingProxy(req))

# {% get_settings [use_default_site=True] [as name] %} (Wagtail's get_settings tag)
struct GetSettingsNode <: Juango.Node
    kwargs::Vector{Tuple{String,Juango.FilterExpr}}
    target::String
end
function parse_get_settings(p, t)
    bits = Juango.split_contents(t.contents)[2:end]
    target = "settings"
    if length(bits) >= 2 && bits[end-1] == "as"
        target = bits[end]
        bits = bits[1:end-2]
    end
    GetSettingsNode(isempty(bits) ? Tuple{String,Juango.FilterExpr}[] : Juango.parse_kwargs(bits), target)
end
function Juango.render!(io::IO, n::GetSettingsNode, ctx::Juango.Context)
    use_default = false
    for (k, fe) in n.kwargs
        k == "use_default_site" || throw(ArgumentError("get_settings: unexpected keyword argument '$k'"))
        use_default = Juango.truthy(Juango.eval_fe(fe, ctx))
    end
    req = Juango.lookup(ctx, "request")
    ctx[n.target] = use_default ? SettingProxy(get(objects(Site); is_default_site = true)) :
                    req isa Request ? SettingProxy(req) : SettingProxy(nothing)
    nothing
end

function cms_settings_tag_library()
    lib = Juango.TagLibrary("cms_settings_tags")
    Juango.tag!(lib, "get_settings", parse_get_settings)
    lib
end
