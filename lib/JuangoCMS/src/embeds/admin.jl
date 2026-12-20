# The editor's embed chooser (Wagtail's wagtail.embeds.views.chooser): a modal asking for a URL, whose embed is put in
# rich text (the "embed" feature's toolbar button), and its editor HTML (Wagtail's embed_to_editor_html).

"""
    embed_to_editor_html(url) -> String

A URL's embed as the rich text editor shows it (Wagtail's embed_to_editor_html): `cms/embeds/embed_editor.html`, a
placeholder with the embed's title, provider, author and thumbnail. Throws an EmbedException when it can't be found.
"""
embed_to_editor_html(url) =
    string(Juango.render_to_string("cms/embeds/embed_editor.html", Dict{String,Any}("embed" => get_embed(string(url)))))

"Rich text's stored media embed in the editor (Wagtail's editor-html MediaEmbedHandler): \"\" when it can't be found."
function media_embed_editor_html(a)
    url = get(a, "url", "")
    Juango.is_installed("cmsembeds") || return "<div data-embedtype=\"media\" data-url=\"" * Juango.escape_html(url) * "\"></div>"
    try
        embed_to_editor_html(url)
    catch err
        err isa EmbedException || rethrow()
        ""
    end
end

"The chooser's form (Wagtail's EmbedForm): the URL, prefixed `embed-chooser`."
embed_chooser_form(; data = nothing, initial = Dict{Symbol,Any}()) =
    Juango.Form([:url => Juango.CharField(label = gettext("URL"), required = true,
                                          validators = Any[Juango.URLValidator(; message = gettext("Please enter a valid URL"))])];
                data = data, initial = initial, prefix = "embed-chooser", name = "EmbedForm")

require_embeds_app() = Juango.is_installed("cmsembeds") || throw(Http404("The embeds app isn't installed"))
embed_chooser_step(req, form) =
    modal_response(req, "embeds/chooser.html", Dict{String,Any}("form" => form, "form_html" => SafeString(image_form_html(form)),
                                                                "upload_url" => admin_url("embeds_chooser_upload"));
                   json_data = Dict{String,Any}("step" => "chooser"))

"The chooser's first step (Wagtail's `chooser`): the URL form, filled from the query (`?url=` when an embed is edited)."
function embeds_chooser_view(req::Request)
    require_embeds_app()
    embed_chooser_step(req, embed_chooser_form(; initial = Dict{Symbol,Any}(Symbol(k) => v for (k, v) in pairs(req.GET))))
end

"""
The URL submitted (Wagtail's `chooser_upload`): its embed's editor HTML and data (step `embed_chosen`), or the form again
with "Cannot find an embed for this URL." (or Embed.ly's errors).
"""
function embeds_chooser_upload_view(req::Request)
    require_embeds_app()
    req.method == "POST" || return embed_chooser_step(req, embed_chooser_form())
    form = embed_chooser_form(; data = req.POST)
    if Juango.is_valid(form)
        url = string(form.cleaned_data[:url])
        error = try
            html = embed_to_editor_html(url)
            e = get_embed(url)
            data = Dict{String,Any}("embedType" => e.type, "url" => e.url, "providerName" => e.provider_name, "authorName" => e.author_name,
                                    "thumbnail" => e.thumbnail_url, "title" => e.title)
            return modal_response(req, nothing, nothing; json_data = Dict{String,Any}("step" => "embed_chosen", "embed_html" => html, "embed_data" => data))
        catch err
            err isa AccessDeniedEmbedlyException ? gettext("There seems to be a problem with your embedly API key. Please check your settings.") :
            err isa EmbedlyException ? gettext("There seems to be an error with Embedly while trying to embed this URL. Please try again later.") :
            err isa EmbedException ? gettext("Cannot find an embed for this URL.") : rethrow()
        end
        Juango.add_error!(form, :url, error)
    end
    embed_chooser_step(req, form)
end

cms_embeds_admin_urls(v) = Any[
    Juango.path("embeds/chooser/", v(embeds_chooser_view); name = "embeds_chooser"),
    Juango.path("embeds/chooser/upload/", v(embeds_chooser_upload_view); name = "embeds_chooser_upload"),
]

"`purge_embeds` (Wagtail's): deletes every kept embed, so each is asked for again."
function purge_embeds_command(opts = nothing; io = Juango.cmd_stdout())
    n = Juango.count(objects(Embed))
    Juango.delete!(objects(Embed))
    println(io, "Successfully deleted $n embeds")
    nothing
end
