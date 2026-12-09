# Panels (Wagtail's wagtail.admin.panels): how a page type's editing form is laid out, and which of its fields it has.
# A page type's panels come from three functions, each with a default:
#
#     JuangoCMS.content_panels(::Type{BlogPage}) = [TitleFieldPanel(:title), FieldPanel(:date), FieldPanel(:body)]
#     JuangoCMS.promote_panels(::Type{BlogPage}) = [...]      # default: slug, SEO title, meta description, menus
#     JuangoCMS.settings_panels(::Type{BlogPage}) = [...]     # default: the scheduled publishing panel
#
# The default content panels are the title and every field the page type adds to Page (Wagtail's are the title only:
# a field that isn't in a panel isn't in the form). `edit_handler(T)` puts the three in tabs; define it for another
# layout. `page_form(T; data, instance, parent_page)` is the form the editor shows.

abstract type Panel end

"""
    FieldPanel(field_name; widget = nothing, heading = nothing, classname = "", help_text = nothing, read_only = false,
               required_on_save = nothing)

A model field in the form. `read_only` shows its value without an input. A draft may be saved with the field empty
unless `required_on_save` (by default: the title and slug, and a field that can't be NULL and isn't text or JSON).
"""
struct FieldPanel <: Panel
    field_name::Symbol
    widget::Any
    heading::Union{Nothing,String}
    classname::String
    help_text::Union{Nothing,String}
    read_only::Bool
    required_on_save::Union{Nothing,Bool}
end
FieldPanel(field_name; widget = nothing, heading = nothing, classname = "", help_text = nothing, read_only::Bool = false,
           required_on_save = nothing) =
    FieldPanel(Symbol(field_name), widget, heading === nothing ? nothing : string(heading), string(classname),
               help_text === nothing ? nothing : string(help_text), read_only, required_on_save)
"A page's title, in large type (Wagtail's TitleFieldPanel)."
TitleFieldPanel(field_name = :title; classname = "title", kw...) = FieldPanel(field_name; classname = classname, kw...)

"Panels grouped under a heading (Wagtail's MultiFieldPanel); `FieldRowPanel` puts them side by side; `ObjectList` is a tab's."
struct PanelGroup <: Panel
    kind::Symbol                       # :multifield, :fieldrow, :objectlist, :tabbed
    children::Vector{Panel}
    heading::Union{Nothing,String}
    classname::String
    help_text::Union{Nothing,String}
end
group(kind, children, heading, classname, help_text) =
    PanelGroup(kind, collect(Panel, children), heading === nothing ? nothing : string(heading), string(classname),
               help_text === nothing ? nothing : string(help_text))
MultiFieldPanel(children; heading = nothing, classname = "", help_text = nothing) = group(:multifield, children, heading, classname, help_text)
FieldRowPanel(children; heading = nothing, classname = "", help_text = nothing) = group(:fieldrow, children, heading, classname, help_text)
ObjectList(children; heading = nothing, classname = "", help_text = nothing) = group(:objectlist, children, heading, classname, help_text)
"Tabs, one for each of `children` (`ObjectList`s), as Wagtail's TabbedInterface."
TabbedInterface(children; heading = nothing, classname = "", help_text = nothing) = group(:tabbed, children, heading, classname, help_text)
"The go-live and expiry dates (Wagtail's PublishingPanel)."
PublishingPanel(; heading = "Scheduled publishing", classname = "publishing", kw...) =
    MultiFieldPanel([FieldPanel(:go_live_at), FieldPanel(:expire_at)]; heading = heading, classname = classname, kw...)

"Text for the editor (Wagtail's HelpPanel): `content` is HTML."
struct HelpPanel <: Panel
    content::String
    heading::Union{Nothing,String}
    classname::String
end
HelpPanel(content = ""; heading = nothing, classname = "") = HelpPanel(string(content), heading === nothing ? nothing : string(heading), string(classname))

# --- a page type's panels ----------------------------------------------------------------------------------------

"The fields a page type adds to Page, as the default content panels show them."
function own_editable_fields(@nospecialize(T))
    base = Set(f.name for f in all_fields(Page))
    Symbol[f.name for f in all_fields(T) if f.editable && !(f.name in base) && !(f.kind === :o2o && f.name === parent_accessor(T))]
end

"`content_panels(T)`: the panels of a page type's Content tab (the title and the fields the type adds, by default)."
content_panels(@nospecialize(T)) = Panel[TitleFieldPanel(:title); Panel[FieldPanel(n) for n in own_editable_fields(T)]]
"`promote_panels(T)`: the Promote tab's panels: the slug, SEO title and meta description, and whether it's in menus."
promote_panels(@nospecialize(T)) = Panel[
    MultiFieldPanel([FieldPanel(:slug), FieldPanel(:seo_title), FieldPanel(:search_description)]; heading = gettext("For search engines")),
    MultiFieldPanel([FieldPanel(:show_in_menus)]; heading = gettext("For site menus"))]
"`settings_panels(T)`: the Settings tab's panels: scheduled publishing."
settings_panels(@nospecialize(T)) = Panel[PublishingPanel()]

"""
    edit_handler(T) -> Panel

A page type's form layout (Wagtail's `get_edit_handler`): its content, promote and settings panels in tabs (an empty one
left out). Define it for a page type to lay its form out otherwise.
"""
function edit_handler(@nospecialize(T))
    tabs = Panel[]
    for (ps, heading, cls) in ((content_panels(T), gettext("Content"), ""), (promote_panels(T), gettext("Promote"), ""),
                               (settings_panels(T), gettext("Settings"), "settings"))
        isempty(ps) || push!(tabs, ObjectList(ps; heading = heading, classname = cls))
    end
    TabbedInterface(tabs)
end

"The field panels in a panel, in order."
field_panels(p::FieldPanel) = FieldPanel[p]
field_panels(p::PanelGroup) = reduce(vcat, (field_panels(c) for c in p.children); init = FieldPanel[])
field_panels(p::Panel) = FieldPanel[]

"Whether a draft may be saved with this field empty (Wagtail's deferred required fields)."
function defers_required(p::FieldPanel, @nospecialize(T))
    p.required_on_save === nothing || return !p.required_on_save
    p.field_name in (:title, :slug) && return false
    f = Juango.findfield(modelmeta(T), p.field_name)
    f === nothing && return true
    f.null || f.kind in (:char, :text, :email, :url, :json, :streamfield)
end

# --- the page form ------------------------------------------------------------------------------------------------

"A page form's field as the editor has it: a StreamField's value isn't sent back as a hidden initial value; the slug may be left empty (it's made from the title)."
function cms_formfield(f)
    if f.kind === :streamfield && f.form !== nothing
        f.form[:show_hidden_initial] = false
    end
    f.name === :slug && (f.blank = true)
    f
end

"""
    page_form(T; data = nothing, files = nothing, instance = nothing, parent_page = nothing, deferred = false) -> Form

The editor's form for a page of type `T` (Wagtail's WagtailAdminPageForm): the fields of its panels, checking that the
slug is free under `parent_page` and the scheduled dates make sense. `deferred` is a draft's save: the fields that allow
it may be left empty (`page_form_valid(form)` validates it so).
"""
function page_form(@nospecialize(T); data = nothing, files = nothing, instance = nothing, parent_page = nothing, deferred::Bool = false)
    h = edit_handler(T)
    fps = [p for p in field_panels(h) if !p.read_only]
    widgets = Dict{Symbol,Any}(p.field_name => p.widget for p in fps if p.widget !== nothing)
    names = unique!(Symbol[p.field_name for p in fps])
    form = Juango.ModelForm(T; data = data, files = files, instance = instance, fields = names, widgets = widgets,
                            formfield_callback = cms_formfield, clean = PageFormClean(parent_page))
    for p in fps
        p.help_text === nothing || ((i = findfirst(x -> x.name === p.field_name, form.fields)) === nothing || (form.fields[i].help_text = p.help_text))
    end
    if deferred
        defer = Set(p.field_name for p in fps if defers_required(p, T))
        for fld in form.fields
            fld.name in defer && (fld.blank = true)
        end
        form.initial[:__deferred__] = true
    end
    form
end
is_deferred_form(form) = get(form.initial, :__deferred__, false) === true

"Validate a page form (with deferred validation for a draft's)."
page_form_valid(form) = with_deferred_validation(() -> Juango.is_valid(form), is_deferred_form(form))

struct PageFormClean
    parent_page::Any
end
function (c::PageFormClean)(form)
    cd = form.cleaned_data
    slug = get(cd, :slug, nothing)
    if slug !== nothing && !isempty(slug) && c.parent_page !== nothing && !slug_is_available(slug, c.parent_page, form.instance)
        Juango.add_error!(form, :slug, Juango.interpolate(gettext("The slug '%(page_slug)s' is already in use within the parent page."),
                                                          Dict("page_slug" => slug)))
    end
    go, ex = get(cd, :go_live_at, nothing), get(cd, :expire_at, nothing)
    if go !== nothing && ex !== nothing && go > ex
        msg = gettext("Go live date/time must be before expiry date/time")
        Juango.add_error!(form, :go_live_at, msg)
        Juango.add_error!(form, :expire_at, msg)
    end
    ex !== nothing && ex < timezone_now() && Juango.add_error!(form, :expire_at, gettext("Expiry date/time must be in the future."))
    haskey(cd, :first_published_at) && cd[:first_published_at] === nothing && delete!(cd, :first_published_at)
    nothing
end

"Whether the form has the scheduled publishing fields (Wagtail's `show_schedule_publishing_toggle`)."
show_schedule_publishing_toggle(form) = any(f -> f.name === :go_live_at, form.fields)

# --- rendering panels ----------------------------------------------------------------------------------------------

"""
    render_panel(panel, form; instance = nothing) -> String

A panel's HTML with the form's fields (their errors and help); `instance` shows a read-only field's value.
"""
function render_panel(p::FieldPanel, form; instance = nothing)
    i = findfirst(f -> f.name === p.field_name, form.fields)
    if i === nothing
        p.read_only || return ""
        v = instance === nothing ? nothing : getproperty(instance, p.field_name)
        mf = Juango.findfield(modelmeta(typeof(instance)), p.field_name)
        label = something(p.heading, mf === nothing ? string(p.field_name) : uppercasefirst(string(mf.verbose_name)))
        return "<div class=\"field read-only " * hesc(p.classname) * "\"><div class=\"field-label\">" * hesc(label) * "</div>" *
               "<div class=\"field-content\">" * hesc(v === nothing ? "" : string(v)) * "</div></div>"
    end
    fld = form.fields[i]
    bf = Juango.BoundField(form, fld)
    errs = get(form.errors, fld.name, String[])
    self_errors = fld.widget isa BlockWidget                     # (a stream shows its errors at its blocks)
    cls = "field field-" * hesc(fld.name) * " " * hesc(string(fld.kind)) * (isempty(p.classname) ? "" : " " * hesc(p.classname)) *
          (fld.blank ? "" : " required") * (isempty(errs) ? "" : " error")
    label = p.heading === nothing ? Juango.label_html(fld) : hesc(p.heading)
    id = Juango.html_id(form, fld)
    io = IOBuffer()
    print(io, "<div class=\"", cls, "\">")
    if fld.widget isa BlockWidget
        print(io, "<div class=\"field-label\">", label, "</div>")
    else
        print(io, "<label for=\"", hesc(id), "\">", label, fld.blank ? "" : " <span class=\"required\">*</span>", "</label>")
    end
    print(io, "<div class=\"field-content\">", Juango.widget_html(bf), "</div>")
    isempty(something(fld.help_text, "")) || print(io, "<p class=\"help\">", fld.help_text isa SafeString ? fld.help_text.s : hesc(fld.help_text), "</p>")
    (self_errors || isempty(errs)) || print(io, "<ul class=\"error-message\">", join("<li>" * hesc(e) * "</li>" for e in errs), "</ul>")
    print(io, "</div>")
    String(take!(io))
end
render_panel(p::HelpPanel, form; instance = nothing) =
    "<div class=\"help-panel " * hesc(p.classname) * "\">" * (p.heading === nothing ? "" : "<h3>" * hesc(p.heading) * "</h3>") * p.content * "</div>"
"Whether any of a panel's fields has an error."
panel_has_errors(p::Panel, form) = any(fp -> haskey(form.errors, fp.field_name), field_panels(p))
function render_panel(p::PanelGroup, form; instance = nothing)
    io = IOBuffer()
    if p.kind === :tabbed
        print(io, "<div class=\"tabs\" data-tabs><div class=\"tab-nav\" role=\"tablist\">")
        # (a tab's id from its heading, as Wagtail's: "tab-content", "tab-promote")
        heading(i, c) = something(c isa PanelGroup ? c.heading : nothing, "Tab $i")
        tab_id(i, c) = "tab-" * (s = Juango.slugify(heading(i, c)); isempty(s) ? string(i) : s)
        for (i, c) in enumerate(p.children)
            err = c isa Panel && panel_has_errors(c, form)
            print(io, "<a href=\"#", tab_id(i, c), "\" id=\"", tab_id(i, c), "-label\" role=\"tab\" class=\"tab-link", i == 1 ? " active" : "",
                  err ? " errors" : "", "\" data-tab=\"", tab_id(i, c), "\">", hesc(heading(i, c)), "</a>")
        end
        print(io, "</div>")
        for (i, c) in enumerate(p.children)
            print(io, "<section id=\"", tab_id(i, c), "\" class=\"tab-panel", i == 1 ? " active" : "", "\" role=\"tabpanel\">", render_panel(c, form; instance), "</section>")
        end
        print(io, "</div>")
    elseif p.kind === :objectlist
        print(io, "<div class=\"object-list ", hesc(p.classname), "\">")
        foreach(c -> print(io, render_panel(c, form; instance)), p.children)
        print(io, "</div>")
    else
        print(io, "<fieldset class=\"panel ", p.kind === :fieldrow ? "field-row " : "multi-field ", hesc(p.classname), "\">")
        p.heading === nothing || print(io, "<legend>", hesc(p.heading), "</legend>")
        p.help_text === nothing || print(io, "<p class=\"help\">", hesc(p.help_text), "</p>")
        foreach(c -> print(io, render_panel(c, form; instance)), p.children)
        print(io, "</fieldset>")
    end
    String(take!(io))
end
