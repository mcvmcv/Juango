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
               required_on_save = nothing, permission = nothing, icon = nothing, attrs = nothing)

A model field in the form. `read_only` shows its value without an input. A draft may be saved with the field empty
unless `required_on_save` (by default: the title and slug, and a field that can't be NULL and isn't text or JSON).
`permission` ("app.codename", or "superuser") limits the field to the users who have it (`panel_for_user`: every editor
form is made for its user's panels, the page editor's, the snippets' and the settings' alike). `icon` is the icon by its
heading (`panel_icon`: by default the field type's, as Wagtail's), `attrs` the HTML attributes of its element (`true` a
bare attribute, `false` none, as Django's widget attrs), and a `classname` with "collapsed" starts it collapsed.
"""
struct FieldPanel <: Panel
    field_name::Symbol
    widget::Any
    heading::Union{Nothing,String}
    classname::String
    help_text::Union{Nothing,String}
    read_only::Bool
    required_on_save::Union{Nothing,Bool}
    permission::Union{Nothing,String}
    disable_comments::Union{Nothing,Bool}
    icon::Union{Nothing,String}
    attrs::Dict{String,Any}
    title_sync::Any                    # a TitleFieldPanel's TitleSync, else nothing
end
FieldPanel(field_name, widget, heading, classname, help_text, read_only, required_on_save, permission, disable_comments) =
    FieldPanel(field_name, widget, heading, classname, help_text, read_only, required_on_save, permission, disable_comments, nothing, Dict{String,Any}(), nothing)
FieldPanel(field_name, widget, heading, classname, help_text, read_only, required_on_save, permission, disable_comments, icon, attrs) =
    FieldPanel(field_name, widget, heading, classname, help_text, read_only, required_on_save, permission, disable_comments, icon, attrs, nothing)
FieldPanel(field_name; widget = nothing, heading = nothing, classname = "", help_text = nothing, read_only::Bool = false,
           required_on_save = nothing, permission = nothing, disable_comments = nothing, icon = nothing, attrs = nothing, title_sync = nothing) =
    FieldPanel(Symbol(field_name), widget, heading === nothing ? nothing : string(heading), string(classname),
               help_text === nothing ? nothing : string(help_text), read_only, required_on_save,
               permission === nothing ? nothing : string(permission), disable_comments === nothing ? nothing : Bool(disable_comments),
               panel_icon_name(icon), panel_attrs(attrs), title_sync)
"A panel's `icon` option: nothing, or the icon's name."
panel_icon_name(icon) = icon === nothing || icon == "" ? nothing : string(icon)
"A panel's `attrs` option as a Dict of attribute names to values."
panel_attrs(attrs) = attrs === nothing ? Dict{String,Any}() : Dict{String,Any}(string(k) => v for (k, v) in pairs(attrs))
"A TitleFieldPanel's options: whether the sync applies to a live object, its placeholder, and the fields it fills."
struct TitleSync
    apply_if_live::Bool
    placeholder::Any                   # true (\"Title*\", \"Page title*\" for a page), false/nothing/\"\" (none), or the text
    targets::Vector{Symbol}
end
"""
    TitleFieldPanel(field_name = :title; apply_if_live = false, classname = "title", placeholder = true, targets = [:slug], kw...)

A page's title, in large type (Wagtail's TitleFieldPanel), whose value is copied to its `targets` as it's typed: the
slug, urlified by its `SlugInput` (Wagtail's w-sync and w-slug controllers), until the slug is changed by hand. Not on a
live object (one with `live` true), unless `apply_if_live`. `placeholder`: `true` is \"Page title*\" for a page and
\"Title*\" for another model, `false`, `nothing` or `""` none, else the text (a widget's own placeholder wins). It works on
any model's form, a snippet's say: `TitleFieldPanel(:name; targets = [:code])`.
"""
TitleFieldPanel(field_name = :title; apply_if_live::Bool = false, classname = "title", placeholder = true, targets = nothing, kw...) =
    FieldPanel(field_name; classname = classname, kw...,
               title_sync = TitleSync(apply_if_live, placeholder, targets === nothing ? Symbol[:slug] : Symbol[Symbol(t) for t in targets]))
"Whether a panel is a TitleFieldPanel."
is_title_field_panel(p) = p isa FieldPanel && p.title_sync !== nothing
const TITLE_SYNC_ACTIONS = "focus->w-sync#check blur->w-sync#apply change->w-sync#apply keyup->w-sync#apply"
"""
The widget attributes a TitleFieldPanel adds to its field's widget (Wagtail's TitleFieldPanel `BoundPanel.get_attrs`):
the w-sync controller and actions (merged with the widget's own), the targets' ids and the placeholder.
"""
function title_sync_attrs(p::FieldPanel, form, widget_attrs::AbstractDict, @nospecialize(instance))
    ts = p.title_sync::TitleSync
    attrs = Dict{String,Any}()
    attrs["data-controller"] = join(filter(!isempty, [string(get(widget_attrs, "data-controller", "")), "w-sync"]), " ")
    live = instance !== nothing && instance.pk !== nothing && hasproperty(instance, :live) && getproperty(instance, :live) === true
    if ts.apply_if_live || !live
        attrs["data-action"] = join(filter(!isempty, [string(get(widget_attrs, "data-action", "")), TITLE_SYNC_ACTIONS]), " ")
    end
    names = Set(f.name for f in form.fields)
    attrs["data-w-sync-target-value"] = join(["#" * Juango.html_id(form, form.fields[findfirst(f -> f.name === t, form.fields)])
                                              for t in ts.targets if t in names], ", ")
    ph = ts.placeholder
    if ph === true
        M = form.model isa Type ? form.model : instance === nothing ? nothing : typeof(instance)
        ph = (M !== nothing && is_page_model(M) ? gettext("Page title") : gettext("Title")) * "*"
    end
    (ph === false || ph === nothing || ph == "") || haskey(widget_attrs, "placeholder") || (attrs["placeholder"] = string(ph))
    attrs
end
"A TitleFieldPanel's field's widget with `title_sync_attrs`: a copy, the form's own left as it was."
function title_sync_widget(p::FieldPanel, form, fld, @nospecialize(instance))
    w = fld.widget
    if w === nothing
        w = fld.kind === :text ? Juango.Textarea() : fld.kind in (:char, :slug, :url, :email) ? Juango.TextInput() : nothing
        w === nothing && return nothing
    elseif w isa Juango.BuiltinWidget
        w = copy(w)
    else
        return nothing
    end
    merge!(w.attrs, title_sync_attrs(p, form, w.attrs, instance))
    w
end

"""
    field_comments_enabled(panel, form) -> Bool

Whether editors may comment on a FieldPanel's field (Wagtail's `FieldPanel.BoundPanel.comments_enabled`): as
`disable_comments` says, else every editable field but a StreamField (whose blocks take comments of their own).
"""
function field_comments_enabled(p::FieldPanel, form)
    (p.disable_comments === nothing && !p.read_only) || return p.disable_comments !== true
    pf = plain_form(form)
    i = findfirst(f -> f.name === p.field_name, pf.fields)
    i === nothing || !(pf.fields[i].widget isa BlockWidget)
end

"""
Panels grouped under a heading (Wagtail's MultiFieldPanel); `FieldRowPanel` puts them side by side; `ObjectList` is a
tab's. `permission` ("app.codename", or "superuser"), as a FieldPanel's, leaves the whole group out for users without it.
`icon` is the icon by the heading, `attrs` the HTML attributes of the group's element, and a `classname` with "collapsed"
starts it collapsed (Wagtail's panel options).
"""
struct PanelGroup <: Panel
    kind::Symbol                       # :multifield, :fieldrow, :objectlist, :tabbed
    children::Vector{Panel}
    heading::Union{Nothing,String}
    classname::String
    help_text::Union{Nothing,String}
    permission::Union{Nothing,String}
    icon::Union{Nothing,String}
    attrs::Dict{String,Any}
end
PanelGroup(kind, children, heading, classname, help_text) = PanelGroup(kind, children, heading, classname, help_text, nothing)
PanelGroup(kind, children, heading, classname, help_text, permission) =
    PanelGroup(kind, children, heading, classname, help_text, permission, nothing, Dict{String,Any}())
group(kind, children, heading, classname, help_text, permission = nothing, icon = nothing, attrs = nothing) =
    PanelGroup(kind, Panel[as_panel(c) for c in children], heading === nothing ? nothing : string(heading), string(classname),
               help_text === nothing ? nothing : string(help_text), permission === nothing ? nothing : string(permission),
               panel_icon_name(icon), panel_attrs(attrs))
MultiFieldPanel(children; heading = nothing, classname = "", help_text = nothing, permission = nothing, icon = nothing, attrs = nothing) =
    group(:multifield, children, heading, classname, help_text, permission, icon, attrs)
FieldRowPanel(children; heading = nothing, classname = "", help_text = nothing, permission = nothing, icon = nothing, attrs = nothing) =
    group(:fieldrow, children, heading, classname, help_text, permission, icon, attrs)
ObjectList(children; heading = nothing, classname = "", help_text = nothing, permission = nothing, icon = nothing, attrs = nothing) =
    group(:objectlist, children, heading, classname, help_text, permission, icon, attrs)
"Tabs, one for each of `children` (`ObjectList`s), as Wagtail's TabbedInterface."
TabbedInterface(children; heading = nothing, classname = "", help_text = nothing, permission = nothing, icon = nothing, attrs = nothing) =
    group(:tabbed, children, heading, classname, help_text, permission, icon, attrs)
"The go-live and expiry dates (Wagtail's PublishingPanel)."
PublishingPanel(; heading = "Scheduled publishing", classname = "publishing", kw...) =
    MultiFieldPanel([FieldPanel(:go_live_at), FieldPanel(:expire_at)]; heading = heading, classname = classname, kw...)

"""
    HelpPanel(content = ""; heading = nothing, classname = "", template = nothing, attrs = nothing, icon = nothing)

Text for the editor (Wagtail's HelpPanel): `content` is HTML. `template` renders the whole panel instead (its context:
`self`, the panel, with `content`, `heading`, `classname` and `attrs`, which the template writes as `{{ self.attrs_html }}`).
"""
struct HelpPanel <: Panel
    content::String
    heading::Union{Nothing,String}
    classname::String
    template::Union{Nothing,String}
    attrs::Dict{String,Any}
    icon::Union{Nothing,String}
end
HelpPanel(content, heading, classname) = HelpPanel(content, heading, classname, nothing, Dict{String,Any}(), nothing)
HelpPanel(content = ""; heading = nothing, classname = "", template = nothing, attrs = nothing, icon = nothing) =
    HelpPanel(string(content), heading === nothing ? nothing : string(heading), string(classname),
              template === nothing ? nothing : string(template), panel_attrs(attrs), panel_icon_name(icon))
"""
    InlinePanel(relation_name; panels = nothing, heading = "", label = "", min_num = nothing, max_num = nothing,
                classname = "", help_text = nothing, icon = nothing, attrs = nothing)

The child objects of a child relation (a `ParentalKey`'s `related_name`) edited in the page's form, each with its own
panels (Wagtail's InlinePanel): a formset of the children, with buttons to add, delete and (for an `Orderable` child
model) move them. `panels` are the child's panels (field names stand for `FieldPanel`s); by default the child model's
`model_panels`, else its editable fields but the ParentalKey. An InlinePanel among a child's panels edits that child's
own children (nested formsets). `heading` defaults to the label, else the relation's name (\"Carousel items\");
`label` names one child (\"Add <label>\") and defaults to the child model's `verbose_name`. `min_num` and `max_num`
limit the number of children (a draft may be saved with fewer than `min_num`). `icon` and `attrs` as a FieldPanel's.
"""
struct InlinePanel <: Panel
    relation_name::Symbol
    panels::Union{Nothing,Vector{Panel}}
    heading::String
    label::String
    min_num::Union{Nothing,Int}
    max_num::Union{Nothing,Int}
    classname::String
    help_text::Union{Nothing,String}
    # (bound to an editor's user, `Some(user)`, when its child panels are the child model's: they're filtered for the
    # user when they're read, by `inline_child_panels`; nothing when unbound)
    for_user::Union{Nothing,Some}
    icon::Union{Nothing,String}
    attrs::Dict{String,Any}
    # (a MultipleChooserPanel's: the child's ForeignKey that the "Add" button's chooser fills; nothing for an InlinePanel)
    chooser_field_name::Union{Nothing,Symbol}
end
InlinePanel(rn, panels, heading, label, min_num, max_num, classname, help_text) =
    InlinePanel(rn, panels, heading, label, min_num, max_num, classname, help_text, nothing)
InlinePanel(rn, panels, heading, label, min_num, max_num, classname, help_text, for_user) =
    InlinePanel(rn, panels, heading, label, min_num, max_num, classname, help_text, for_user, nothing, Dict{String,Any}(), nothing)
function InlinePanel(relation_name; panels = nothing, heading = "", label = "", min_num = nothing, max_num = nothing,
                     classname = "", help_text = nothing, icon = nothing, attrs = nothing, chooser_field_name = nothing)
    rn = Symbol(relation_name)
    h = !isempty(something(heading, "")) ? string(heading) : !isempty(something(label, "")) ? uppercasefirst(string(label)) :
        uppercasefirst(replace(string(rn), '_' => ' '))
    InlinePanel(rn, panels === nothing ? nothing : Panel[as_panel(x) for x in panels], h, string(something(label, "")),
                min_num, max_num, string(classname), help_text === nothing ? nothing : string(help_text), nothing,
                panel_icon_name(icon), panel_attrs(attrs), chooser_field_name === nothing ? nothing : Symbol(chooser_field_name))
end
"An InlinePanel with other child panels or user (the rest kept)."
with_inline_panels(p::InlinePanel, panels, for_user = p.for_user) =
    InlinePanel(p.relation_name, panels, p.heading, p.label, p.min_num, p.max_num, p.classname, p.help_text, for_user, p.icon,
                p.attrs, p.chooser_field_name)
"""
    MultipleChooserPanel(relation_name; chooser_field_name, panels = nothing, label = "", min_num = nothing,
                         max_num = nothing, kw...) -> InlinePanel

An InlinePanel whose children each choose an object (Wagtail's MultipleChooserPanel): its "Add" button opens the chooser
of the child's `chooser_field_name` ForeignKey (an image, document, snippet or page chooser), where several objects may
be chosen (images and documents; the others one at a time), and adds a child for each, its chooser filled in.
"""
function MultipleChooserPanel(relation_name; chooser_field_name, kw...)
    chooser_field_name === nothing && throw(ArgumentError("MultipleChooserPanel(:$relation_name): chooser_field_name is required"))
    InlinePanel(relation_name; chooser_field_name = chooser_field_name, kw...)
end
is_multiple_chooser(p::InlinePanel) = p.chooser_field_name !== nothing
"A panel from a panel definition: a field's name stands for its `FieldPanel` (as Wagtail's panel lists)."
as_panel(p::Panel) = p
as_panel(p::Union{Symbol,AbstractString}) = FieldPanel(p)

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
"`settings_panels(T)`: the Settings tab's panels: scheduled publishing, and the comments (`CommentPanel`, admin/comments.jl) unless WAGTAILADMIN_COMMENTS_ENABLED is false."
settings_panels(@nospecialize(T)) = comments_enabled() ? Panel[PublishingPanel(), CommentPanel()] : Panel[PublishingPanel()]
"""
    model_panels(T) -> panels or nothing

A (non-page) model's panels, as an InlinePanel of its objects shows them when it isn't given its own (Wagtail's
`Model.panels`); field names stand for `FieldPanel`s. Nothing (the default): its editable fields.

    JuangoCMS.model_panels(::Type{EventPageSpeaker}) = [:first_name, :last_name, InlinePanel(:awards; label = "award")]
"""
model_panels(@nospecialize(T)) = nothing

"""
    edit_handler(T) -> Panel

A page type's form layout (Wagtail's `get_edit_handler`): its content, promote and settings panels in tabs (an empty one
left out). In a panel list, a field's name stands for its FieldPanel and a child relation's for its InlinePanel
(`content_panels(::Type{BlogPage}) = [:title, :body, :related_links]`). Define it for a page type to lay its form out otherwise.
"""
function edit_handler(@nospecialize(T))
    tabs = Panel[]
    for (ps, heading, cls) in ((content_panels(T), gettext("Content"), ""), (promote_panels(T), gettext("Promote"), ""),
                               (settings_panels(T), gettext("Settings"), "settings"))
        # (a child relation's name in the list is its InlinePanel, a field's its FieldPanel, as Wagtail's panel lists)
        isempty(ps) || push!(tabs, ObjectList(Panel[model_as_panel(T, x) for x in ps]; heading = heading, classname = cls))
    end
    TabbedInterface(tabs)
end

"""
    panel_for_user(panel, user) -> Panel or nothing

The panel as `user` sees it (Wagtail's panel `permission`, applied when a panel is bound to a request): without the
panels whose `permission` the user lacks, nor the groups none of whose panels are left (nothing: none is left).
"""
panel_for_user(p::FieldPanel, user) = panel_permitted(p.permission, user) ? p : nothing
function panel_for_user(p::PanelGroup, user)
    panel_permitted(p.permission, user) || return nothing
    children = Panel[c for c in (panel_for_user(c, user) for c in p.children) if c !== nothing]
    # (a group none of whose panels are shown isn't shown either: Wagtail's PanelGroup.is_shown)
    isempty(children) && !isempty(p.children) && return nothing
    PanelGroup(p.kind, children, p.heading, p.classname, p.help_text, p.permission, p.icon, p.attrs)
end
# (an InlinePanel's child panels from the child model's `model_panels` are filtered when they're read: the panel only
# keeps the user)
panel_for_user(p::InlinePanel, user) = p.panels === nothing ? with_inline_panels(p, nothing, Some(user)) :
    with_inline_panels(p, Panel[c for c in (panel_for_user(c, user) for c in p.panels) if c !== nothing], nothing)
panel_for_user(p::Panel, user) = p
"Whether a panel's `permission` lets the user see it (Wagtail's Panel.BoundPanel.is_shown): none, or a user who has it (\"superuser\": a superuser)."
panel_permitted(permission, user) = permission === nothing || (user !== nothing && Juango.has_perm(user, permission))
"The panels of a form as `user` sees them (`panel_for_user`), an empty ObjectList when none is shown: what every editor form is made from."
bound_panels(p::Panel, user) = something(panel_for_user(p, user), ObjectList(Panel[]))

"The field panels in a panel, in order (not those of its InlinePanels' children)."
field_panels(p::FieldPanel) = FieldPanel[p]
field_panels(p::PanelGroup) = reduce(vcat, (field_panels(c) for c in p.children); init = FieldPanel[])
field_panels(p::Panel) = FieldPanel[]
field_panels(ps::AbstractVector) = reduce(vcat, (field_panels(c) for c in ps); init = FieldPanel[])
"""
    get_form_options(panel) -> Dict{String,Any}

The form fields a panel adds to its form (Wagtail's `Panel.get_form_options`): `"fields"`, their names, and `"widgets"`,
a name => widget Dict. A FieldPanel's is its field (none when it's read-only), a group's its children's; an InlinePanel's
formset comes from `inline_panels`. A panel type of your own (`struct MyPanel <: Panel`) adds fields to the form with a
method of it, and shows them with a method of `render_panel(p, form; instance)`:

    JuangoCMS.get_form_options(p::MyPanel) = Dict{String,Any}("fields" => [:start, :end], "widgets" => Dict(:start => DateInput()))
"""
get_form_options(p::Panel) = Dict{String,Any}()
get_form_options(p::FieldPanel) =
    p.read_only ? Dict{String,Any}() :
    Dict{String,Any}("fields" => Symbol[p.field_name], "widgets" => p.widget === nothing ? Dict{Symbol,Any}() : Dict{Symbol,Any}(p.field_name => p.widget))
get_form_options(p::PanelGroup) = merge_form_options(p.children)
function merge_form_options(ps)
    fields, widgets = Symbol[], Dict{Symbol,Any}()
    for c in ps
        o = get_form_options(c)
        append!(fields, Symbol[Symbol(n) for n in get(o, "fields", ())])
        for (k, w) in get(o, "widgets", Dict())
            widgets[Symbol(k)] = w
        end
    end
    Dict{String,Any}("fields" => unique!(fields), "widgets" => widgets)
end
"The field names and widgets of a panel's (or panels') form: `get_form_options`'s."
function form_fields_and_widgets(h)
    o = h isa AbstractVector ? merge_form_options(h) : get_form_options(h)
    Symbol[Symbol(n) for n in get(o, "fields", ())], Dict{Symbol,Any}(Symbol(k) => w for (k, w) in get(o, "widgets", Dict()))
end
"The InlinePanels in a panel, in order (not those nested in another InlinePanel's children)."
inline_panels(p::InlinePanel) = InlinePanel[p]
inline_panels(p::PanelGroup) = reduce(vcat, (inline_panels(c) for c in p.children); init = InlinePanel[])
inline_panels(p::Panel) = InlinePanel[]
inline_panels(ps::AbstractVector) = reduce(vcat, (inline_panels(c) for c in ps); init = InlinePanel[])

"The child relation an InlinePanel edits, on model `T` (an `ArgumentError` if `T` has none of the name)."
function inline_relation(@nospecialize(T), p::InlinePanel)
    for r in child_relations(T)
        r.name === p.relation_name && return r
    end
    throw(ArgumentError("InlinePanel(:$(p.relation_name)): $(nameof(T)) has no child relation (ParentalKey) named '$(p.relation_name)'"))
end
"""
The child's panels of an InlinePanel: its own, else the child model's `model_panels` (as the panel's user sees them, when
it's bound to one: `panel_for_user`), else its editable fields but the ParentalKey.
"""
function inline_child_panels(p::InlinePanel, r::ChildRelation)
    p.panels === nothing || return p.panels
    mp = model_panels(r.model)
    if mp !== nothing
        ps = Panel[model_as_panel(r.model, x) for x in mp]
        p.for_user === nothing && return ps
        user = something(p.for_user)
        return Panel[c for c in (panel_for_user(c, user) for c in ps) if c !== nothing]
    end
    C = r.model
    names = Symbol[f.name for f in all_fields(C) if f.editable && !f.primary_key && f.name !== r.field.name &&
                                                   !(f.kind === :o2o && f.name === parent_accessor(C))]
    append!(names, Symbol[f.name for f in modelmeta(Juango.concrete_model(C)).m2m if f.editable])
    # (a TaggableManager is a form field too, as Wagtail's extract_panel_definitions_from_model_class: its tags field)
    append!(names, Symbol[g.name for g in taggable_managers(C) if g.editable])
    Panel[FieldPanel(n) for n in names]
end
"An InlinePanel's label (one child: \"Add <label>\"): its own, else the child model's verbose name."
inline_label(p::InlinePanel, r::ChildRelation) = isempty(p.label) ? string(modelmeta(r.model).verbose_name) : p.label

"Whether a draft may be saved with this field empty (Wagtail's deferred required fields)."
function defers_required(p::FieldPanel, @nospecialize(T))
    p.required_on_save === nothing || return !p.required_on_save
    p.field_name in (:title, :slug) && return false
    f = Juango.findfield(modelmeta(T), p.field_name)
    f === nothing && return true
    f.null || f.kind in (:char, :text, :email, :url, :json, :streamfield)
end

# --- the page form ------------------------------------------------------------------------------------------------

"""
    AdminFormClass(; clean = nothing, clean_fields = Dict(), extra_fields = [], widgets = Dict(), name = "WagtailAdminPageForm")

A model's own editor form class (Wagtail's `base_form_class`, a subclass of WagtailAdminPageForm or WagtailAdminModelForm),
given by a method of `base_form_class`:

- `clean(form)`: checks after the form's own, as a `clean` method; `form` is the page's own form (`form.cleaned_data`).
  A `ValidationError` it throws is a non-field error (one with a field's name is that field's); or `Juango.add_error!`.
- `clean_fields`: `field name => clean_<field>` functions, `(form, value) -> value` (throw `ValidationError` to refuse).
- `extra_fields`: `name => form field` pairs, fields the form has that aren't the model's (a panel can show them:
  `FieldPanel(:code)`); they aren't saved or kept in revisions.
- `widgets`: `field name => widget`, as `Meta.widgets` (a panel's own widget wins).

    JuangoCMS.base_form_class(::Type{EventPage}) = AdminFormClass(; clean = function (form)
        d = form.cleaned_data
        a, b = get(d, :date_from, nothing), get(d, :date_to, nothing)
        a !== nothing && b !== nothing && a > b && throw(ValidationError("The end date must be after the start date"))
    end)
"""
struct AdminFormClass
    clean::Any
    clean_fields::Dict{Symbol,Any}
    extra_fields::Vector{Pair{Symbol,Any}}
    widgets::Dict{Symbol,Any}
    name::String
end
AdminFormClass(; clean = nothing, clean_fields = Dict{Symbol,Any}(), extra_fields = Pair{Symbol,Any}[], widgets = Dict{Symbol,Any}(),
               name = "WagtailAdminPageForm") =
    AdminFormClass(clean, Dict{Symbol,Any}(Symbol(k) => v for (k, v) in clean_fields), Pair{Symbol,Any}[Symbol(k) => v for (k, v) in extra_fields],
                   Dict{Symbol,Any}(Symbol(k) => v for (k, v) in widgets), string(name))
Base.show(io::IO, c::AdminFormClass) = print(io, "<AdminFormClass ", c.name, ">")
const DEFAULT_ADMIN_FORM_CLASS = AdminFormClass()
"Runs a form class's `clean_fields` and `clean` on a form (an image or document form's base, `WAGTAILIMAGES_IMAGE_FORM_BASE`)."
function run_form_class_clean!(c::AdminFormClass, form)
    cd = form.cleaned_data
    for (n, fn) in c.clean_fields
        haskey(cd, n) || continue
        try
            cd[n] = fn(form, cd[n])
        catch e
            e isa Juango.ValidationError || rethrow()
            for ms in values(e.errors), m in ms
                Juango.add_error!(form, n, m)
            end
            delete!(cd, n)
        end
    end
    c.clean === nothing && return nothing
    try
        c.clean(form)
    catch e
        e isa Juango.ValidationError || rethrow()
        Juango.add_error!(form, nothing, e)
    end
    nothing
end

"""
    base_form_class(T) -> AdminFormClass

The editor form class of a page type (or a snippet or other model edited with panels): Wagtail's `base_form_class`.
`AdminFormClass()` (no checks of its own) by default; define a method to give a model its own.
"""
base_form_class(@nospecialize(T)) = DEFAULT_ADMIN_FORM_CLASS
# (a method returning something else: the default form, and wagtailadmin.E001 from the checks)
page_form_class(@nospecialize(T)) = (c = base_form_class(T); c isa AdminFormClass ? c : DEFAULT_ADMIN_FORM_CLASS)

# (kind, to, override): register_form_field_override's registry
const FORM_FIELD_OVERRIDES = Tuple{Symbol,Any,Any}[]
"A model field type's kind: a kind (`:date`, `:fk`, ...) as it is, or a field constructor's (`DateField`, `ForeignKey`)."
function form_override_kind(c)
    c isa Symbol && return c
    c isa AbstractString && return Symbol(c)
    c === Juango.ForeignKey && return :fk
    c === Juango.OneToOneField && return :o2o
    try
        return c().kind
    catch
        throw(ImproperlyConfigured("register_form_field_override: $(repr(c)) isn't a model field type"))
    end
end
"""
    register_form_field_override(db_field_class; to = nothing, override, exact_class = false)

The form field the editor's forms make for a model field type (Wagtail's `register_form_field_override`, its
`WagtailAdminModelForm`'s overrides): `db_field_class` is a field constructor (`DateField`, `ForeignKey`, ...) or its
kind (`:date`, `:fk`), `override` a Dict of the form field's options (`:widget`, or another of the field's properties;
a widget may be given as a type or function to call) or a function of the model field that returns one. `to` (only for
a ForeignKey) limits it to keys to that model or its children. A field given its own widget (by a panel, or the field's
`widget`) keeps it; the latest registration for a field wins. JuangoCMS's own: the page, image, document and snippet
choosers for keys to them, and `SlugInput` for slugs.

    register_form_field_override(ForeignKey; to = Event, override = Dict(:widget => EventChooser))
    register_form_field_override(DateField; override = Dict(:widget => () -> DateInput(attrs = Dict("type" => "date"))))
"""
function register_form_field_override(db_field_class; to = nothing, override = nothing, exact_class::Bool = false)
    override === nothing && throw(ImproperlyConfigured("register_form_field_override must be passed an 'override' keyword argument"))
    k = form_override_kind(db_field_class)
    to === nothing || k in (:fk, :o2o) ||
        throw(ImproperlyConfigured("The 'to' argument on register_form_field_override is only valid for ForeignKey fields"))
    push!(FORM_FIELD_OVERRIDES, (k, to, override))
    nothing
end
"Whether model `R` is `to` or below it (a Julia subtype, or a page type below a page type)."
function form_override_to_matches(R, to)
    R isa Type || return false
    T = to isa Type ? to : Juango.get_model(string(to))
    R === T && return true
    R <: T && return true
    is_page_model(R) && is_page_model(T) && is_subpage_model(R, T)
end
"The override registered for a model field (`to` ones first), or nothing."
function form_field_override_for(f)
    R = f.kind in (:fk, :o2o) ? Juango.related_model(f) : nothing
    for i in reverse(eachindex(FORM_FIELD_OVERRIDES))
        (k, to, o) = FORM_FIELD_OVERRIDES[i]
        k === f.kind && to !== nothing && form_override_to_matches(R, to) && return o
    end
    for i in reverse(eachindex(FORM_FIELD_OVERRIDES))
        (k, to, o) = FORM_FIELD_OVERRIDES[i]
        k === f.kind && to === nothing && return o
    end
    nothing
end
"Applies a registered override to a form field that has no widget of its own."
function apply_form_field_override!(f)
    o = form_field_override_for(f)
    o === nothing && return f
    o isa AbstractDict || (o = o(f))
    for (k, v) in pairs(o)
        k = Symbol(k)
        if k === :widget
            f.widget === nothing || continue
            f.widget = v isa Union{Juango.AbstractWidget,Juango.Widget} ? deepcopy(v) : v()
        else
            setproperty!(f, k, v)
        end
    end
    f
end

"A page form's field as the editor has it: a StreamField's value isn't sent back as a hidden initial value; the slug may be left empty (it's made from the title)."
function cms_formfield(f)
    apply_form_field_override!(f)
    f.kind === :slug && f.widget === nothing && (f.widget = SlugInput())
    f.kind in (:date, :datetime, :time) && f.widget === nothing && admin_date_widget!(f)
    if f.kind === :streamfield && f.form !== nothing
        f.form[:show_hidden_initial] = false
    end
    f.name === :slug && (f.blank = true)
    # (a TaggableManager's TagField: the editor's, Wagtail's AdminTagWidget and TagField, admin/tags.jl)
    f.kind === :tags && admin_tag_field!(f)
    # (a ForeignKey to the document model: the document chooser, Wagtail's AdminDocumentChooser)
    f.kind === :fk && f.widget === nothing && Juango.related_model(f) <: AbstractDocument && (f.widget = AdminDocumentChooser())
    # (a ForeignKey to the image model or to a page: their choosers, Wagtail's AdminImageChooser and AdminPageChooser
    # with the page type as its target, WagtailAdminModelForm's formfield overrides)
    f.kind === :fk && f.widget === nothing && Juango.related_model(f) === get_image_model() && (f.widget = AdminImageChooser())
    f.kind === :fk && f.widget === nothing && is_page_model(Juango.related_model(f)) &&
        (f.widget = AdminPageChooser(; target_models = Any[Juango.related_model(f)]))
    # (a ForeignKey to a snippet model: its chooser, Wagtail's AdminSnippetChooser)
    f.kind === :fk && f.widget === nothing && is_snippet_model(Juango.related_model(f)) && (f.widget = AdminSnippetChooser(Juango.related_model(f)))
    f
end

"""
    page_form(T; data = nothing, files = nothing, instance = nothing, parent_page = nothing, deferred = false,
              handler = edit_handler(T), for_user = <the editor's user>) -> Form or ClusterForm

The editor's form for a page of type `T` (Wagtail's WagtailAdminPageForm): the fields of its panels, checking that the
slug is free under `parent_page` and the scheduled dates make sense. `deferred` is a draft's save: the fields that allow
it may be left empty (`page_form_valid(form)` validates it so), the InlinePanels' children's too, and an InlinePanel may
have fewer children than its `min_num`.

A page type whose panels have InlinePanels (or a ParentalManyToManyField) gets a `ClusterForm`: `cf.form` is the page's
own form, `cf.formsets` a formset for each InlinePanel (named by its relation; nested InlinePanels give the rows nested
formsets, with no extra rows: the editor adds them). `save!(cf; commit = false)` leaves the children in memory on the
page, for a revision. Other page types get a plain `Form`. `handler` is the panels the form is made for (the page type's
`edit_handler` by default; Wagtail's `panel.bind_to_model(T).get_form_class()`). Panels with a `CommentPanel` give a
ClusterForm with the page's comments (`cf.formsets["comments"]`, checked for `for_user`: by default the user of the log
context the editor's views run in) and the `comment_notifications` box (admin/comments.jl). `api_clean` is the v3 API's
checks (`api_base_form_class`), run after the page type's `page_form_clean`. `form_user` (`for_user` by default) is the user
the form's checks see (`form_for_user(form)`, Wagtail's `form.for_user`).
"""
function page_form(@nospecialize(T); data = nothing, files = nothing, instance = nothing, parent_page = nothing, deferred::Bool = false,
                   handler = nothing, for_user = active_log_context().user, api_clean = nothing, form_user = for_user)
    h = handler === nothing ? edit_handler(T) : handler
    for_user === nothing || (h = bound_panels(h, for_user))      # (the panels bound to the editor's user: Wagtail's FieldPanel `permission`)
    cmt = is_page_model(T) && has_comment_panel(h)            # (the comments: admin/comments.jl)
    fps = [p for p in field_panels(h) if !p.read_only]
    fc = page_form_class(T)
    # (the panels' fields, custom panels' too: get_form_options)
    names, pwidgets = form_fields_and_widgets(h)
    widgets = merge(fc.widgets, pwidgets)
    # (the form class's own fields: those a panel shows, where it shows them)
    extra = Pair{Symbol,Any}[n => f for (n, f) in fc.extra_fields if n in names]
    ips = inline_panels(h)
    pfc = PageFormClean(parent_page, T, Ref{Any}(nothing), fc, api_clean)
    # (a ParentalManyToManyField or a TaggableManager on the form: a ClusterForm, which has their values in memory)
    if isempty(ips) && !cmt && !any(f -> f.name in names, child_m2m_relations(T)) && !any(g -> g.name in names, taggable_managers(T))
        form = Juango.ModelForm(T; data = data, files = files, instance = instance, fields = names, widgets = widgets,
                                formfield_callback = cms_formfield, clean = pfc, extra_fields = extra)
    elseif cmt
        cls = clusterform_factory(T; fields = names, widgets = widgets, formfield_callback = cms_formfield, clean = pfc,
                                  formsets = inline_formset_options(T, ips), extra_fields = vcat(extra, comment_notifications_fields()))
        form = cls(data; files = files, instance = instance,
                   initial = Dict{Symbol,Any}(:comment_notifications => comment_notifications_initial(instance, for_user)))
        add_comment_formset!(form, data, files, for_user)
    else
        cls = clusterform_factory(T; fields = names, widgets = widgets, formfield_callback = cms_formfield,
                                  clean = pfc, formsets = inline_formset_options(T, ips), extra_fields = extra)
        form = cls(data; files = files, instance = instance)
    end
    pfc.form[] = form
    pf = plain_form(form)
    pf.initial[:__for_user__] = form_user                 # (the form's user: `form_for_user(form)`, Wagtail's `form.for_user`)
    for p in fps
        p.help_text === nothing || ((i = findfirst(x -> x.name === p.field_name, pf.fields)) === nothing || (pf.fields[i].help_text = p.help_text))
    end
    if deferred
        defer = Set(p.field_name for p in fps if defers_required(p, T))
        for fld in pf.fields
            fld.name in defer && !fld.blank && (fld.blank = true; push!(get!(() -> Set{Symbol}(), pf.initial, :__deferred_fields__), fld.name))
        end
        form isa ClusterForm && defer_inline_children!(form, T, ips)
        pf.initial[:__deferred__] = true
    end
    form
end
"A page form's own form: a ClusterForm's ModelForm, or the form itself."
plain_form(form) = form isa ClusterForm ? form.form : form
"""
    form_for_user(form) -> user or nothing

The user an editor form is for (Wagtail's `WagtailAdminModelForm.for_user`): the editor's user in the editor's views,
the token's user in the v3 API. A form class's `clean` and `clean_fields` functions can read it:

    JuangoCMS.base_form_class(::Type{ValidatedPage}) = AdminFormClass(; clean_fields = Dict(:foo => function (form, v)
        u = form_for_user(form)
        (u !== nothing && u.is_superuser && v == "superbar") || v == "bar" || throw(ValidationError("Field foo must be bar"))
        v
    end))
"""
form_for_user(form) = get(plain_form(form).initial, :__for_user__, nothing)
is_deferred_form(form) = get(plain_form(form).initial, :__deferred__, false) === true

"The formset options of InlinePanels for `clusterform_factory` (Wagtail's InlinePanel.get_form_options), nested ones too."
function inline_formset_options(@nospecialize(T), ips::Vector{InlinePanel})
    out = Dict{Symbol,Any}()
    for ip in ips
        r = inline_relation(T, ip)
        cps = inline_child_panels(ip, r)
        names, widgets = form_fields_and_widgets(cps)
        o = Dict{Symbol,Any}(:fields => names, :widgets => widgets,
                             :min_num => ip.min_num, :validate_min => ip.min_num !== nothing,
                             :max_num => ip.max_num, :validate_max => ip.max_num !== nothing,
                             :extra => 0, :formfield_callback => cms_formfield)    # (no extra rows: the editor adds them)
        sub = inline_panels(cps)
        isempty(sub) || (o[:formsets] = inline_formset_options(r.model, sub))
        out[ip.relation_name] = o
    end
    out
end

# A draft's InlinePanels (Wagtail's defer_required_fields on the formsets): the children's fields that allow it may be
# empty, and there may be fewer children than `min_num`.
function defer_inline_children!(cf::ClusterForm, @nospecialize(T), ips::Vector{InlinePanel})
    for ip in ips
        cfs = get(cf.formsets, string(ip.relation_name), nothing)
        cfs === nothing && continue
        r = inline_relation(T, ip)
        cps = inline_child_panels(ip, r)
        defer = Set(p.field_name for p in field_panels(cps) if !p.read_only && defers_required(p, r.model))
        cfs.formset.min_num = 0
        sub = inline_panels(cps)
        for row in cfs.forms
            for fld in row.form.fields
                fld.name in defer && (fld.blank = true)
            end
            isempty(sub) || defer_inline_children!(row, r.model, sub)
        end
    end
    cf
end

"Validate a page form (with deferred validation for a draft's)."
page_form_valid(form) = with_deferred_validation(() -> Juango.is_valid(form), is_deferred_form(form))
"""
After `save!(form; commit = false)` and `add_child!`: the new page's standard many-to-many fields and plain
TaggableManagers' tags (a ClusterTaggableManager's are written with the page). Django's `save_m2m`.
"""
page_form_save_m2m!(form) = (form isa ClusterForm && form.m2m_pending && Juango.save_m2m!(form); nothing)

"""
    page_form_clean(T, form)

A page type's own checks in its editor form, after the page form's (Wagtail's `base_form_class` with a `clean`): `form`
is the whole form (a `ClusterForm` when the page has InlinePanels: its formsets are `form.formsets`, their rows not
validated yet); add errors with `Juango.add_error!` (to `plain_form(form)` for the page's own fields). None by default.
"""
page_form_clean(@nospecialize(T), form) = nothing

struct PageFormClean
    parent_page::Any
    model::Any
    form::Base.RefValue{Any}           # (the whole form, a ClusterForm's too, for page_form_clean)
    form_class::AdminFormClass         # (the model's base_form_class: its clean_<field>s and clean)
    api_clean::Any                     # (the v3 API's checks, `api_base_form_class(T)`: nothing, or `form -> nothing`)
end
PageFormClean(parent_page, model, form) = PageFormClean(parent_page, model, form, DEFAULT_ADMIN_FORM_CLASS, nothing)
function (c::PageFormClean)(form)
    cd = form.cleaned_data
    # (the form class's clean_<field> functions, as Django runs them: a ValidationError is the field's error)
    for (n, fn) in c.form_class.clean_fields
        haskey(cd, n) || continue
        try
            cd[n] = fn(form, cd[n])
        catch e
            e isa Juango.ValidationError || rethrow()
            for ms in values(e.errors), m in ms
                Juango.add_error!(form, n, m)
            end
            delete!(cd, n)
        end
    end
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
    # (the form class's clean, then the page type's page_form_clean; a ValidationError is a non-field error)
    c.form_class.clean === nothing || c.form_class.clean(form)
    page_form_clean(c.model, something(c.form[], form))
    c.api_clean === nothing || c.api_clean(something(c.form[], form))
    nothing
end

"Whether the form has the scheduled publishing fields (Wagtail's `show_schedule_publishing_toggle`)."
show_schedule_publishing_toggle(form) = any(f -> f.name === :go_live_at, form.fields)

# --- rendering panels ----------------------------------------------------------------------------------------------

# --- panel options in the HTML: icons, attrs, collapsing (Wagtail's panel `icon`, `attrs` and "collapsed") ------------

"Whether a panel starts collapsed (a `classname` with \"collapsed\", as Wagtail's)."
starts_collapsed(classname) = any(==("collapsed"), split(classname))
"""
The button that collapses and expands a panel (Wagtail's panel toggle): the editor's script toggles the panel's
`collapsed` class, which hides all but its heading.
"""
panel_toggle_html(collapsed::Bool) =
    "<button type=\"button\" class=\"panel-toggle\" data-panel-toggle aria-expanded=\"" * (collapsed ? "false" : "true") *
    "\" title=\"" * hesc(gettext("Toggle section")) * "\">" * icon_html("arrow-down"; classname = "icon panel-toggle-icon").s * "</button>"
"A panel's element's classes: its own, but \"collapsed\" (an error inside: expanded)."
panel_classes(classname, has_errors::Bool) = has_errors ? join(filter(!=("collapsed"), split(classname)), " ") : classname
"`<svg>` of a panel's icon, or \"\"."
panel_icon_html(icon) = icon === nothing ? "" : icon_html(icon; classname = "icon panel-icon").s

const DEFAULT_FIELD_ICONS = Dict{Symbol,String}(:date => "date", :time => "time", :datetime => "date", :url => "link-external",
                                                :tags => "tag", :email => "mail", :text => "pilcrow", :float => "decimal",
                                                :decimal => "decimal", :bool => "tick-inverse")
"A chooser widget's icon (Wagtail's widget `icon`): nothing for other widgets."
widget_icon(w) = nothing
widget_icon(::RichTextArea) = "pilcrow"
"""
    panel_icon(panel, form = nothing) -> String or nothing

The icon by a panel's heading (Wagtail's `BoundPanel.icon`): its `icon`, else, for a FieldPanel, its field type's (a
date's \"date\", a URL's \"link-external\", text's \"pilcrow\"...; a ForeignKey's chooser's: \"image\" for an image).
"""
panel_icon(p::Panel, form = nothing) = hasproperty(p, :icon) ? p.icon : nothing
function panel_icon(p::FieldPanel, form = nothing)
    p.icon === nothing || return p.icon
    form === nothing && return nothing
    pf = plain_form(form)
    i = findfirst(f -> f.name === p.field_name, pf.fields)
    i === nothing && return nothing
    fld = pf.fields[i]
    wi = widget_icon(fld.widget)
    (wi !== nothing || fld.kind === :fk) && return wi
    get(DEFAULT_FIELD_ICONS, fld.kind, nothing)
end
"The panel's type for the editor's script (`window.wagtail.editHandler`'s panels' `type`)."
panel_type_name(p::Panel) = string(nameof(typeof(p)))
panel_type_name(p::PanelGroup) = p.kind === :multifield ? "MultiFieldPanel" : p.kind === :fieldrow ? "FieldRowPanel" :
                                 p.kind === :objectlist ? "ObjectList" : "TabbedInterface"
panel_type_name(p::InlinePanel) = is_multiple_chooser(p) ? "MultipleChooserPanel" : "InlinePanel"

"""
    render_panel(panel, form; instance = nothing) -> String

A panel's HTML with the form's fields (their errors and help); `instance` shows a read-only field's value.
"""
function render_panel(p::FieldPanel, form; instance = nothing)
    form = plain_form(form)
    i = findfirst(f -> f.name === p.field_name, form.fields)
    if i === nothing
        p.read_only || return ""
        v = instance === nothing ? nothing : getproperty(instance, p.field_name)
        mf = Juango.findfield(modelmeta(typeof(instance)), p.field_name)
        label = something(p.heading, mf === nothing ? string(p.field_name) : uppercasefirst(string(mf.verbose_name)))
        return "<div class=\"field read-only " * hesc(p.classname) * "\" data-w-panel=\"FieldPanel\" data-field-name=\"" * hesc(p.field_name) * "\"" *
               Juango.flatatt(p.attrs) * "><div class=\"field-label\">" * panel_icon_html(p.icon) * hesc(label) * "</div>" *
               "<div class=\"field-content\">" * hesc(v === nothing ? "" : string(v)) * "</div></div>"
    end
    fld = form.fields[i]
    if is_title_field_panel(p)
        # (a TitleFieldPanel: its widget with the sync's attributes, for this rendering only)
        sw = title_sync_widget(p, form, fld, instance === nothing ? form.instance : instance)
        if sw !== nothing
            old_widget = fld.widget
            fld.widget = sw
            try
                return render_panel(FieldPanel(p.field_name, p.widget, p.heading, p.classname, p.help_text, p.read_only, p.required_on_save,
                                               p.permission, p.disable_comments, p.icon, p.attrs, nothing), form; instance = instance)
            finally
                fld.widget = old_widget
            end
        end
    end
    bf = Juango.BoundField(form, fld)
    # (a field whose requirement is deferred to publishing still shows as required, as Wagtail's)
    required = !fld.blank || fld.name in get(form.initial, :__deferred_fields__, ())
    errs = get(form.errors, fld.name, String[])
    self_errors = fld.widget isa BlockWidget                     # (a stream shows its errors at its blocks)
    pcls = panel_classes(p.classname, !isempty(errs))
    cls = "field field-" * hesc(fld.name) * " " * hesc(string(fld.kind)) * (isempty(pcls) ? "" : " " * hesc(pcls)) *
          (required ? " required" : "") * (isempty(errs) ? "" : " error")
    # (a FieldPanel collapses when it starts collapsed: Wagtail's panels' toggle)
    toggle = starts_collapsed(p.classname) ? panel_toggle_html(isempty(errs)) : ""
    icon = panel_icon_html(panel_icon(p, form))
    label = p.heading === nothing ? Juango.label_html(fld) : hesc(p.heading)
    id = Juango.html_id(form, fld)
    io = IOBuffer()
    print(io, "<div class=\"", cls, "\" data-w-panel=\"FieldPanel\" data-field-name=\"", hesc(fld.name), "\"", Juango.flatatt(p.attrs), ">")
    if fld.widget isa BlockWidget
        print(io, "<div class=\"field-label\">", icon, label, toggle, "</div>")
    else
        # (the icon by the label, not in it: the label stays the field's name)
        print(io, icon, "<label for=\"", hesc(id), "\">", label, required ? " <span class=\"required\">*</span>" : "", "</label>", toggle)
    end
    print(io, "<div class=\"field-content\">", Juango.widget_html(bf), "</div>")
    # (Wagtail's add comment button, on the fields that take comments of a form that has them)
    if show_comments_toggle(form) && field_comments_enabled(p, form)
        print(io, "<button type=\"button\" class=\"button button-small button-secondary w-field__comment-button\" data-comment-add data-contentpath=\"",
              hesc(fld.name), "\"", fld.widget isa RichTextArea ? " data-comment-richtext" : "", " aria-label=\"", hesc(gettext("Add comment")), "\">",
              "<svg class=\"icon icon-comment-add\" aria-hidden=\"true\"><use href=\"#icon-comment-add\"></use></svg></button>")
    end
    help = something(p.help_text, fld.help_text, Some(nothing))
    isempty(something(help, "")) || print(io, "<p class=\"help\">", help isa SafeString ? help.s : hesc(help), "</p>")
    (self_errors || isempty(errs)) || print(io, "<ul class=\"error-message\">", join("<li>" * hesc(e) * "</li>" for e in errs), "</ul>")
    print(io, "</div>")
    String(take!(io))
end
function render_panel(p::HelpPanel, form; instance = nothing)
    if p.template !== nothing
        # (Wagtail's HelpPanel `template`: the whole panel, from the panel's content, heading, classname and attrs)
        me = Dict{String,Any}("content" => SafeString(p.content), "heading" => p.heading, "classname" => p.classname,
                              "attrs" => p.attrs, "attrs_html" => SafeString(Juango.flatatt(p.attrs)), "icon" => p.icon)
        return string(render_to_string(p.template, Dict{String,Any}("self" => me, "instance" => instance)))
    end
    "<div class=\"help-panel " * hesc(p.classname) * "\" data-w-panel=\"HelpPanel\"" * Juango.flatatt(p.attrs) * ">" *
        (p.heading === nothing ? "" : "<h3>" * panel_icon_html(p.icon) * hesc(p.heading) * "</h3>") * p.content * "</div>"
end
"Whether any of a panel's fields has an error, or one of its InlinePanels' formsets (a child's, or the formset's own)."
function panel_has_errors(p::Panel, form)
    pf = plain_form(form)
    any(fp -> haskey(pf.errors, fp.field_name), field_panels(p)) && return true
    form isa ClusterForm || return false
    any(ip -> inline_has_errors(ip, form), inline_panels(p))
end
function inline_has_errors(ip::InlinePanel, cf::ClusterForm)
    cfs = get(cf.formsets, string(ip.relation_name), nothing)
    (cfs === nothing || cfs.formset.data === nothing) && return false
    fs = cfs.formset
    fs.validated || return false
    isempty(Juango.non_form_errors(fs)) || return true
    sub = inline_panels(inline_child_panels(ip, inline_relation(cf.class.model, ip)))
    for row in cfs.forms
        Juango.marked_delete(fs, row.form) && continue
        isempty(row.form.errors) || return true
        any(x -> inline_has_errors(x, row), sub) && return true
    end
    false
end

"""
    render_panel(::InlinePanel, form)

Wagtail's inline_panel.html: the formset's management form and errors, a child for each row (its panels, hidden `id`,
`DELETE` and `ORDER` inputs, and buttons to move it up or down and delete it), an empty child in a `<template>` (its
names with `__prefix__` for the index) and an "Add <label>" button. A bound valid formset's rows show in their new order.
"""
function render_panel(p::InlinePanel, form; instance = nothing)
    form isa ClusterForm || return ""
    cfs = get(form.formsets, string(p.relation_name), nothing)
    cfs === nothing && return ""
    r = inline_relation(form.class.model, p)
    cps = inline_child_panels(p, r)
    label = inline_label(p, r)
    fs = cfs.formset
    pre = fs.prefix
    rows = collect(ClusterForm, cfs.forms)
    # (a valid formset may have been reordered: its rows in that order when the page's form is shown again, as Wagtail's)
    if fs.can_order && fs.data !== nothing && Juango.is_valid(cfs)
        rows = sort(rows; by = cf -> something(get(cf.form.cleaned_data, :ORDER, nothing), 1), alg = MergeSort)
    end
    io = IOBuffer()
    errs = inline_has_errors(p, form)
    pcls = panel_classes(p.classname, errs)
    print(io, "<fieldset class=\"panel inline-panel", isempty(pcls) ? "" : " " * hesc(pcls), "\" id=\"inline_panel_", hesc(pre),
          "\" data-inline-panel data-formset-prefix=\"", hesc(pre), "\" data-can-order=\"", fs.can_order ? "true" : "false",
          "\" data-max-forms=\"", fs.max_num, "\" data-w-panel=\"", panel_type_name(p), "\" data-field-name=\"", hesc(p.relation_name), "\"")
    # (a MultipleChooserPanel's chooser: the child's field it fills, Wagtail's `chooserFieldName`)
    is_multiple_chooser(p) && print(io, " data-chooser-field-name=\"", hesc(p.chooser_field_name), "\"")
    print(io, Juango.flatatt(p.attrs), ">")
    print(io, "<legend>", panel_icon_html(p.icon), hesc(p.heading), panel_toggle_html(starts_collapsed(pcls)), "</legend>")
    print(io, Juango.management_form(fs).s)
    nfe = Juango.non_form_errors(fs)
    isempty(nfe) || print(io, "<div class=\"error-message\">", join("<span>" * hesc(e) * "</span>" for e in nfe), "</div>")
    p.help_text === nothing || print(io, "<p class=\"help\">", hesc(p.help_text), "</p>")
    print(io, "<div id=\"id_", hesc(pre), "-FORMS\" class=\"inline-panel-children\">")
    for (i, row) in enumerate(rows)
        render_inline_child(io, p, cps, label, cfs, row, i)
    end
    print(io, "</div>")
    print(io, "<template id=\"id_", hesc(pre), "-EMPTY_FORM_TEMPLATE\">")
    render_inline_child(io, p, cps, label, cfs, Juango.empty_form(cfs), nothing)
    print(io, "</template>")
    add_text = hesc(Juango.interpolate(gettext("Add %(label)s"), Dict("label" => label)))
    print(io, "<div class=\"inline-panel-add\"><button type=\"button\" class=\"button button-small button-secondary inline-panel-add-button\" id=\"id_",
          hesc(pre), "-ADD\"", is_multiple_chooser(p) ? " hidden" : "", ">", add_text, "</button>")
    # (a MultipleChooserPanel's "Add" opens the chooser instead, Wagtail's OPEN_MODAL button)
    is_multiple_chooser(p) && print(io, "<button type=\"button\" class=\"button button-small button-secondary chooser__choose-button\" id=\"id_",
                                    hesc(pre), "-OPEN_MODAL\" data-multiple-chooser-open>", icon_html(something(p.icon, "plus-inverse")).s, add_text, "</button>")
    print(io, "</div>")
    print(io, "</fieldset>")
    String(take!(io))
end

# One child of an InlinePanel (Wagtail's inline_panel_child.html); `pos` is its place (nothing: the empty form's).
function render_inline_child(io::IO, p::InlinePanel, cps::Vector{Panel}, label::AbstractString, cfs::ChildFormSet, row::ClusterForm, pos)
    f = row.form
    fs = cfs.formset
    deleted = pos !== nothing && fs.data !== nothing && fs.can_delete && Juango.marked_delete(fs, f)
    print(io, "<div data-inline-panel-child id=\"inline_child_", hesc(f.prefix), "\" class=\"inline-panel-child\" data-contentpath-disabled",
          deleted ? " hidden" : "", ">")
    print(io, "<div class=\"inline-panel-child-header\"><h3 class=\"inline-panel-child-heading\">", hesc(uppercasefirst(label)),
          "<span data-inline-panel-child-count></span></h3><div class=\"inline-panel-controls\">")
    if fs.can_order
        # (a handle to drag the child to its place, Wagtail's data-inline-panel-child-drag; the buttons stay)
        print(io, "<button type=\"button\" class=\"button button-small button-secondary\" data-inline-panel-child-drag title=\"",
              hesc(gettext("Drag")), "\" aria-label=\"", hesc(gettext("Drag")), "\">⠿</button>")
        print(io, "<button type=\"button\" class=\"button button-small button-secondary\" data-inline-panel-child-move-up title=\"",
              hesc(gettext("Move up")), "\">↑</button>")
        print(io, "<button type=\"button\" class=\"button button-small button-secondary\" data-inline-panel-child-move-down title=\"",
              hesc(gettext("Move down")), "\">↓</button>")
    end
    delid = "id_" * f.prefix * "-DELETE"
    fs.can_delete && print(io, "<button type=\"button\" class=\"button button-small button-secondary\" id=\"", hesc(delid),
                           "-button\" data-inline-panel-child-delete title=\"", hesc(gettext("Delete")), "\">", hesc(gettext("Delete")), "</button>")
    print(io, "</div></div><div class=\"inline-panel-child-body\">")
    nfe = Juango.non_field_errors(f)
    isempty(nfe) || print(io, "<ul>", join("<li class=\"error-message\"><span>" * hesc(e) * "</span></li>" for e in nfe), "</ul>")
    # (the hidden inputs: the child's id, and DELETE and ORDER, which the editor's script sets)
    j = findfirst(x -> x.name === :id, f.fields)
    j === nothing || print(io, Juango.widget_html(Juango.BoundField(f, f.fields[j])))
    fs.can_delete && print(io, "<input type=\"hidden\" name=\"", hesc(f.prefix), "-DELETE\" id=\"", hesc(delid), "\" value=\"", deleted ? "1" : "", "\">")
    fs.can_order && print(io, "<input type=\"hidden\" name=\"", hesc(f.prefix), "-ORDER\" id=\"id_", hesc(f.prefix), "-ORDER\" value=\"",
                          pos === nothing ? "" : pos, "\">")
    for c in cps
        print(io, render_panel(c, row; instance = row.instance))
    end
    print(io, "</div></div>")
    nothing
end
function render_panel(p::PanelGroup, form; instance = nothing)
    io = IOBuffer()
    if p.kind === :tabbed
        print(io, "<div class=\"tabs\" data-tabs data-w-panel=\"TabbedInterface\"", Juango.flatatt(p.attrs), ">")
        p.help_text === nothing || print(io, "<p class=\"help\">", hesc(p.help_text), "</p>")
        print(io, "<div class=\"tab-nav\" role=\"tablist\">")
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
        print(io, "<div class=\"object-list ", hesc(p.classname), "\" data-w-panel=\"ObjectList\"", Juango.flatatt(p.attrs), ">")
        p.help_text === nothing || print(io, "<p class=\"help\">", hesc(p.help_text), "</p>")
        foreach(c -> print(io, render_panel(c, form; instance)), p.children)
        print(io, "</div>")
    else
        pcls = panel_classes(p.classname, panel_has_errors(p, form))
        print(io, "<fieldset class=\"panel ", p.kind === :fieldrow ? "field-row " : "multi-field ", hesc(pcls), "\" data-w-panel=\"",
              panel_type_name(p), "\"", Juango.flatatt(p.attrs), ">")
        p.heading === nothing || print(io, "<legend>", panel_icon_html(p.icon), hesc(p.heading), panel_toggle_html(starts_collapsed(pcls)), "</legend>")
        p.help_text === nothing || print(io, "<p class=\"help\">", hesc(p.help_text), "</p>")
        foreach(c -> print(io, render_panel(c, form; instance)), p.children)
        print(io, "</fieldset>")
    end
    String(take!(io))
end

# --- checks (Wagtail's wagtail/admin/checks.py) ----------------------------------------------------------------------

"""
    check_panels_in_model(T, context = "model") -> Vector{CheckMessage}

Wagtail's check of a model's panel definitions: a model that isn't a page and has no `edit_handler` method of its own
shows no tabs, so its own `content_panels`, `promote_panels` or `settings_panels` method has no effect
(wagtailadmin.W002: it should give `model_panels`). For a page type, the models of the InlinePanels in its tabs are
checked so (`context` "InlinePanel model"); a snippet's with "snippets".
"""
function check_panels_in_model(@nospecialize(T), context::AbstractString = "model")
    out = Juango.CheckMessage[]
    if is_page_model(T)
        h = edit_handler(T)
        for tab in (h isa PanelGroup ? h.children : Panel[])
            tab isa PanelGroup || continue
            for ip in tab.children
                ip isa InlinePanel || continue
                r = findfirst(r -> r.name === ip.relation_name, child_relations(T))
                r === nothing || append!(out, check_panels_in_model(child_relations(T)[r].model, "InlinePanel model"))
            end
        end
        return out          # (pages have their tabs)
    end
    has_own_method(edit_handler, T) && return out          # (a model with an edit_handler: its tabs are its own)
    for (f, name) in ((content_panels, "content_panels"), (promote_panels, "promote_panels"), (settings_panels, "settings_panels"))
        has_own_method(f, T) || continue
        cname = string(nameof(T))
        short = titlecase(replace(name, "_panels" => ""))
        hint = occursin("InlinePanel", context) ?
            "Ensure that $cname uses `panels` instead of `$name`.\nThere are no tabs on non-Page model editing within InlinePanels." :
            "Ensure that $cname uses `panels` instead of `$name` or set up an `edit_handler` if you want a tabbed editing interface.\n" *
            "There are no default tabs on non-Page models so there will be no $short tab for the $name to render in."
        push!(out, Juango.CheckMessage(:warning, "$cname.$name will have no effect on $context editing"; id = "wagtailadmin.W002", hint = hint))
    end
    out
end

"Wagtail's `inline_panel_model_panels_check` and the snippets' model checks (tag `panels`): wagtailadmin.W002, once each."
function panel_check_messages()
    out = Juango.CheckMessage[]
    for T in page_models()
        Juango.in_checked_apps(T) && append!(out, check_panels_in_model(T))
    end
    for T in SNIPPET_MODELS
        Juango.in_checked_apps(T) && SNIPPET_VIEWSETS[T].edit_handler === nothing && append!(out, check_panels_in_model(T, "snippets"))
    end
    unique(m -> m.msg, out)
end

"Wagtail's `base_form_class_check` (tag `admin`): a page type's `base_form_class` must be an `AdminFormClass` (wagtailadmin.E001)."
function base_form_class_check_messages()
    out = Juango.CheckMessage[]
    for T in page_models()
        Juango.in_checked_apps(T) || continue
        c = base_form_class(T)
        c isa AdminFormClass && continue
        push!(out, Juango.CheckMessage(:error, "$(nameof(T)).base_form_class does not extend WagtailAdminPageForm"; id = "wagtailadmin.E001",
                                       hint = "Ensure that base_form_class(::Type{$(nameof(T))}) returns an AdminFormClass, not $(repr(c))"))
    end
    out
end
register_panel_checks!() = (Juango.register_check!(panel_check_messages; tags = [:panels]);
                            Juango.register_check!(base_form_class_check_messages; tags = [:admin]))
