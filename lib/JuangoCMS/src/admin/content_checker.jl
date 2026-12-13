# --- the content checker: the userbar's "Checks" item and the editor's checks side panel (Wagtail's ContentCheckerItem) ---
#
# The server side of Wagtail's accessibility and content checker: the item's Axe configuration (which rules run on which
# parts of the page, their options, JuangoCMS's own rules and checks, and the messages for each rule), as JSON in
# `<script id="checker-axe-configuration">`, with the dialog's and the side panel's markup (the content metrics, the page's
# metadata and the issues list). The browser side (axe-core and the metrics' calculations) isn't shipped: a project can add
# axe-core and read the configuration.
#
# To change the configuration, either give `ContentCheckerItem` keyword arguments (Wagtail's class attributes), or make
# your own type `<: AbstractContentCheckerItem` with methods of `axe_include`, `axe_exclude`, `axe_run_only`, `axe_rules`,
# `axe_custom_rules`, `axe_custom_checks` or `axe_messages` taking `(item, request)` (Wagtail's `get_axe_*` methods; the
# defaults are Wagtail's), and put it in the userbar's items with the `construct_wagtail_userbar` hook in place of the
# `ContentCheckerItem` there. The checks side panel uses the same hook.

"A userbar item that runs the content checker (Wagtail's ContentCheckerItem): your own type gets the defaults below."
abstract type AbstractContentCheckerItem <: UserbarItem end

"The Axe rules Wagtail runs (its `axe_run_only`)."
const DEFAULT_AXE_RUN_ONLY = ["button-name", "empty-heading", "empty-table-header", "frame-title", "heading-order", "input-button-name",
                              "link-name", "p-as-heading", "alt-text-quality", "empty-meta-description"]
"Wagtail's own Axe rules (its `axe_custom_rules`)."
default_axe_custom_rules() = Any[
    Dict{String,Any}("id" => "alt-text-quality", "impact" => "serious", "selector" => "img[alt]", "tags" => ["best-practice"],
                     "any" => ["check-image-alt-text"], "enabled" => true),
    Dict{String,Any}("id" => "empty-meta-description", "impact" => "moderate", "selector" => "h1", "tags" => ["seo"],
                     "any" => ["check-empty-meta-description"], "enabled" => true)]
"Wagtail's own Axe checks (its `axe_custom_checks`)."
default_axe_custom_checks() = Any[
    Dict{String,Any}("id" => "check-image-alt-text", "options" => Dict{String,Any}("pattern" => "\\.(avif|gif|jpg|jpeg|png|svg|webp)\$|_")),
    Dict{String,Any}("id" => "check-empty-meta-description")]
axe_message(name, help) = Dict{String,Any}("error_name" => gettext(name), "help_text" => gettext(help))
"The messages for Wagtail's rules (its `axe_messages`)."
default_axe_messages() = Dict{String,Any}(
    "button-name" => axe_message("Button text is empty", "Use meaningful text for screen reader users"),
    "empty-heading" => axe_message("Empty heading found", "Use meaningful text for screen reader users"),
    "empty-table-header" => axe_message("Table header text is empty", "Use meaningful text for screen reader users"),
    "frame-title" => axe_message("Empty frame title found", "Use a meaningful title for screen reader users"),
    "heading-order" => axe_message("Incorrect heading hierarchy", "Avoid skipping levels"),
    "input-button-name" => axe_message("Input button text is empty", "Use meaningful text for screen reader users"),
    "link-name" => axe_message("Link text is empty", "Use meaningful text for screen reader users"),
    "p-as-heading" => axe_message("Misusing paragraphs as headings", "Use proper heading tags"),
    "alt-text-quality" => axe_message("Image alt text has inappropriate pattern", "Use meaningful text"),
    "empty-meta-description" => axe_message("Meta description is empty", "Add a concise description for search engines"))
"What Axe always leaves out: the userbar itself (Wagtail's `_axe_default_exclude`)."
axe_default_exclude() = Any[Dict{String,Any}("fromShadowDom" => ["wagtail-userbar", "wagtail-inline-userbar"])]

"`axe_include(item, request)`: the CSS selectors of the parts of the page to check (Wagtail's `get_axe_include`)."
axe_include(::AbstractContentCheckerItem, req) = Any["body"]
"`axe_exclude(item, request)`: the selectors to leave out, the userbar always among them (Wagtail's `get_axe_exclude`)."
axe_exclude(::AbstractContentCheckerItem, req) = axe_default_exclude()
"`axe_run_only(item, request)`: the rules (or tags) to run; nothing or empty for all of Axe's (Wagtail's `get_axe_run_only`)."
axe_run_only(::AbstractContentCheckerItem, req) = Any[DEFAULT_AXE_RUN_ONLY...]
"`axe_rules(item, request)`: the rules' options, by rule (Wagtail's `get_axe_rules`)."
axe_rules(::AbstractContentCheckerItem, req) = Dict{String,Any}()
"`axe_custom_rules(item, request)`: rules to add to Axe's (Wagtail's `get_axe_custom_rules`)."
axe_custom_rules(::AbstractContentCheckerItem, req) = default_axe_custom_rules()
"`axe_custom_checks(item, request)`: checks to add to Axe's, for the custom rules (Wagtail's `get_axe_custom_checks`)."
axe_custom_checks(::AbstractContentCheckerItem, req) = default_axe_custom_checks()
"`axe_messages(item, request)`: each rule's `error_name` and `help_text` (Wagtail's `get_axe_messages`)."
axe_messages(::AbstractContentCheckerItem, req) = default_axe_messages()

"""
    ContentCheckerItem(; in_editor = false, axe_include, axe_exclude, axe_run_only, axe_rules, axe_custom_rules,
                       axe_custom_checks, axe_messages)

The userbar's "Checks" item (Wagtail's ContentCheckerItem), its configuration Wagtail's unless given. `axe_exclude` is
added to the userbar's own exclusion. `in_editor`: run in the editor's checks side panel.
"""
struct ContentCheckerItem <: AbstractContentCheckerItem
    in_editor::Bool
    include::Any
    exclude::Any
    run_only::Any
    rules::Any
    custom_rules::Any
    custom_checks::Any
    messages::Any
end
ContentCheckerItem(; in_editor::Bool = false, axe_include = Any["body"], axe_exclude = Any[], axe_run_only = Any[DEFAULT_AXE_RUN_ONLY...],
                   axe_rules = Dict{String,Any}(), axe_custom_rules = default_axe_custom_rules(),
                   axe_custom_checks = default_axe_custom_checks(), axe_messages = default_axe_messages()) =
    ContentCheckerItem(in_editor, axe_include, axe_exclude, axe_run_only, axe_rules, axe_custom_rules, axe_custom_checks, axe_messages)
axe_include(item::ContentCheckerItem, req) = item.include
axe_exclude(item::ContentCheckerItem, req) = vcat(Any[item.exclude...], axe_default_exclude())
axe_run_only(item::ContentCheckerItem, req) = item.run_only
axe_rules(item::ContentCheckerItem, req) = item.rules
axe_custom_rules(item::ContentCheckerItem, req) = item.custom_rules
axe_custom_checks(item::ContentCheckerItem, req) = item.custom_checks
axe_messages(item::ContentCheckerItem, req) = item.messages

"""
    axe_configuration(item, request) -> Dict

The configuration the checker's script reads (Wagtail's `get_axe_configuration`): `context` (`include`, `exclude`),
`options` (`runOnly`, left out when there's none so that Axe runs all its rules, and `rules`), `messages` and `spec`
(`rules`, `checks`).
"""
function axe_configuration(item::AbstractContentCheckerItem, req)
    options = Dict{String,Any}("rules" => axe_rules(item, req))
    run_only = axe_run_only(item, req)
    (run_only === nothing || run_only === false || isempty(run_only)) || (options["runOnly"] = run_only)
    Dict{String,Any}("context" => Dict{String,Any}("include" => axe_include(item, req), "exclude" => axe_exclude(item, req)),
                     "options" => options, "messages" => axe_messages(item, req),
                     "spec" => Dict{String,Any}("rules" => axe_custom_rules(item, req), "checks" => axe_custom_checks(item, req)))
end

"`json_script(value, id)`: the value as JSON in a `<script type=\"application/json\">` (Django's `json_script` filter)."
checker_json_script(value, id) = "<script id=\"" * id * "\" type=\"application/json\">" *
    replace(Juango.JSON.json(value), "<" => "\\u003C", ">" => "\\u003E", "&" => "\\u0026") * "</script>"

"The content metrics' slots and their explanation (Wagtail's shared/content_checks/metrics.html)."
function checker_metrics_html()
    m(label, name) = "<div><h3 class=\"w-my-2 w-text-14 w-text-text-placeholder\">" * Juango.escape_html(gettext(label)) *
                     "</h3><p class=\"w-font-semibold w-text-text-label\" data-metric-value=\"" * name * "\">-</p></div>"
    p(s) = "<p>" * Juango.escape_html(gettext(s)) * "</p>"
    h(s) = "<h3 class=\"w-h3\">" * Juango.escape_html(gettext(s)) * "</h3>"
    "<div class=\"w-flex w-flex-wrap w-gap-x-5 w-gap-y-4\" data-metric-list>" * m("Words", "word-count") * m("Reading time", "reading-time") *
    m("Readability", "readability-score") * "</div>\n<details class=\"w-content-checks-disclosure w-mb-5\" data-content-metrics-explainer><summary>" *
    Juango.escape_html(gettext("This data explained")) * "</summary><div class=\"w-content-checks-disclosure__content\">" *
    h("Words") * p("We extract the main content from the page preview, remove all formatting, and calculate the number of words.") *
    h("Reading time") * p("We calculate reading time from word count, using different reading speeds for different languages.") *
    h("Readability") * p("We use a readability formula based on length of words and sentences. Long sentences and words result in a worse readability score.") *
    "</div></details>\n"
end
"The page metadata section (Wagtail's shared/content_checks/metadata.html), filled in by the checker's script."
function checker_metadata_html()
    e(s) = Juango.escape_html(gettext(s))
    "<div data-metadata-section><h2 class=\"w-my-5 w-text-16 w-font-bold w-text-text-label\">" * e("Page metadata") * "</h2>" *
    "<details class=\"w-content-checks-disclosure w-mb-5\" data-metadata-explainer><summary>" * e("This data explained") * "</summary>" *
    "<div class=\"w-content-checks-disclosure__content\"><h3 class=\"w-h3\">" * e("What is page metadata?") * "</h3><p>" *
    e("Metadata lives in the HTML of the page, and includes the page title and description used by search engines.") * "</p><h3 class=\"w-h3\">" *
    e("How are the lengths calculated?") * "</h3><p>" *
    e("The title length of around 580 pixels or 60 characters, and description length of around 160 characters, are approximations of how this metadata is displayed in search results, rather than hard limits.") *
    "</p></div></details>" *
    "<div class=\"w-content-checks-preview__field w-mb-4\"><h3 class=\"w-my-1 w-text-14 w-text-text-placeholder\">" * e("Title") * "</h3>" *
    "<p class=\"w-content-checks-preview__title\" data-metadata-title></p><p class=\"w-content-checks-preview__length w-help-text w-tabular-nums\" data-metadata-title-length></p></div>" *
    "<div class=\"w-content-checks-preview__field w-mb-4\" data-metadata-description-field hidden><h3 class=\"w-my-1 w-text-14 w-text-text-placeholder\">" * e("Description") * "</h3>" *
    "<p class=\"w-content-checks-preview__description\" data-metadata-description></p><p class=\"w-content-checks-preview__length w-help-text w-tabular-nums\" data-metadata-description-chars></p></div>" *
    "<details class=\"w-content-checks-disclosure w-mb-5\" data-metadata-tags-disclosure><summary>" * e("View more meta tags") * "</summary>" *
    "<dl class=\"w-content-checks-preview__tags\" data-metadata-tags></dl></details></div>\n"
end
checker_issues_html() = "<div><h2 class=\"w-flex w-items-center w-gap-2 w-my-5 w-text-16 w-font-bold\"><span>" * Juango.escape_html(gettext("Issues found")) *
    "</span><span class=\"w-content-checker__count\" data-content-checker-count>0</span></h2><div class=\"w-flex w-flex-col w-gap-2.5\" data-checks-panel></div></div>\n"
checker_row_template(id) = "<template id=\"" * id * "\"><div class=\"w-content-checker__row\" data-content-checker-row><div><h3 class=\"w-content-checker__header\">" *
    "<span class=\"w-content-checker__name\" data-content-checker-name></span></h3><div class=\"w-content-checker__help\" data-content-checker-help></div></div>" *
    "<button class=\"w-content-checker__selector\" data-content-checker-selector aria-label=\"" * Juango.escape_html(gettext("Show issue")) *
    "\" type=\"button\"></button></div></template>\n"

"The \"Checks\" item: its button, its configuration and its results dialog (Wagtail's userbar/item_content_checker.html)."
function render_userbar_item(item::AbstractContentCheckerItem, req)
    title = Juango.escape_html(gettext("Checks"))
    "<li class=\"w-userbar__item\" role=\"presentation\"><button type=\"button\" id=\"checker-trigger\" role=\"menuitem\">" *
    "<span class=\"w-content-checker__count\" data-content-checker-count></span>" * title * "</button>\n" *
    checker_json_script(axe_configuration(item, req), "checker-axe-configuration") * "\n" *
    # (the dialog, moved into the userbar's [data-wagtail-userbar] element by the w-teleport controller)
    "<template data-controller=\"w-teleport\" data-w-teleport-target-value=\"[data-wagtail-userbar]\">" *
    "<div id=\"checker-results\" class=\"w-dialog w-dialog--floating w-dialog--userbar\" role=\"dialog\" aria-labelledby=\"title-text-checker-results\" hidden>" *
    "<h2 id=\"title-text-checker-results\" class=\"w-dialog__title\">" * title * "</h2>\n" *
    checker_metrics_html() * checker_metadata_html() * checker_issues_html() * "</div></template>\n" *
    checker_row_template("w-content-checker-row-template") * "</li>"
end

"""
    checks_axe_configuration(request, obj) -> Dict or nothing

The configuration for the editor's checks side panel (Wagtail's ChecksSidePanel.get_axe_configuration): a
`ContentCheckerItem(in_editor = true)` given to `construct_wagtail_userbar` (with the page, or nothing for another object),
then the first checker item's configuration.
"""
function checks_axe_configuration(req, @nospecialize(obj))
    items = Any[ContentCheckerItem(; in_editor = true)]
    page = obj isa Model && is_page(obj) ? obj : nothing
    for f in get_hooks("construct_wagtail_userbar")
        f(req, items, page)
    end
    for i in items
        i isa AbstractContentCheckerItem && return axe_configuration(i, req)
    end
    nothing
end

"The editor's checks side panel (Wagtail's ChecksSidePanel, shared/side_panels/checks.html), beside the preview panel."
function checks_side_panel_html(req, @nospecialize(obj))
    config = checks_axe_configuration(req, obj)
    "<div class=\"side-panel checks-panel\" data-side-panel=\"checks\" aria-label=\"" * Juango.escape_html(gettext("Checks")) * "\" hidden>\n" *
    checker_row_template("w-content-checker-row-template") *
    "<div class=\"w-divide-y w-divide-border-furniture w-py-6 w-pl-2 lg:w-pl-8 w-gap-3\"><div><h2 class=\"w-my-5 w-text-16 w-font-bold w-text-text-label\">" *
    Juango.escape_html(gettext("Content metrics")) * "</h2>\n" * checker_metrics_html() * "</div>\n" * checker_metadata_html() * checker_issues_html() *
    "</div>\n" * checker_json_script(config, "checker-axe-configuration") * "\n</div>"
end
