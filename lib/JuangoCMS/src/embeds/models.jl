# Embeds (Wagtail's wagtail.embeds): the HTML a provider gives for a media URL (a YouTube video, a tweet...), found by
# the embed finders (finders.jl: oEmbed by default) and kept in the Embed table, which is what rich text's
# `<embed embedtype="media" url="..."/>` and `{% embed url %}` show. An app of its own, "cmsembeds" (Wagtail's
# wagtailembeds), with its own table and migrations (embeds/migrations/):
#
#     configure!(INSTALLED_APPS = [..., "cms", "cmsembeds"])
#     JuangoCMS.get_embed("https://www.youtube.com/watch?v=...")          # an Embed (from the table, else the finders)
#
# Without the app, a stored media embed shows nothing (as Wagtail's without wagtail.embeds).

"An embed couldn't be found (Wagtail's EmbedException)."
abstract type EmbedException <: Exception end
"No finder takes the URL (Wagtail's EmbedUnsupportedProviderException)."
struct EmbedUnsupportedProviderException <: EmbedException
    msg::String
end
EmbedUnsupportedProviderException() = EmbedUnsupportedProviderException("")
"The finder couldn't get the embed (Wagtail's EmbedNotFoundException)."
struct EmbedNotFoundException <: EmbedException
    msg::String
end
EmbedNotFoundException() = EmbedNotFoundException("")
Base.showerror(io::IO, e::EmbedException) = print(io, nameof(typeof(e)), isempty(e.msg) ? "" : ": " * e.msg)

const EMBED_TYPES = ["video" => "Video", "photo" => "Photo", "link" => "Link", "rich" => "Rich"]

"""
The embed of a URL (Wagtail's Embed), kept so it isn't asked for again (until `cache_until`, when the provider says how
long it may be kept); deleting it makes it found again the next time. `hash` is of the URL and the sizes asked for.
"""
@model struct Embed
    url = TextField(verbose_name = "url")
    max_width = SmallIntegerField(null = true, blank = true, verbose_name = "max width")
    hash = CharField(max_length = 32, unique = true, db_index = true, verbose_name = "hash")
    type = CharField(max_length = 10, choices = EMBED_TYPES, verbose_name = "type")
    html = TextField(blank = true, verbose_name = "html")
    title = TextField(blank = true, verbose_name = "title")
    author_name = TextField(blank = true, verbose_name = "author name")
    provider_name = TextField(blank = true, verbose_name = "provider name")
    thumbnail_url = TextField(blank = true, verbose_name = "thumbnail url")
    width = IntegerField(null = true, blank = true, verbose_name = "width")
    height = IntegerField(null = true, blank = true, verbose_name = "height")
    last_updated = DateTimeField(auto_now = true, verbose_name = "last updated")
    cache_until = DateTimeField(null = true, blank = true, db_index = true, verbose_name = "cache until")
    Meta(table = "cmsembeds_embed", app_label = "cmsembeds", verbose_name = "embed", verbose_name_plural = "embeds")
end
Base.show(io::IO, e::Embed) = print(io, e.url)

"Height over width, when both are known (Wagtail's `Embed.ratio`)."
embed_ratio(e::Embed) = (e.width === nothing || e.height === nothing || e.width == 0 || e.height == 0) ? nothing : e.height / e.width
"The ratio as a CSS percentage (Wagtail's `ratio_css`), e.g. \"56.25%\"."
embed_ratio_css(e::Embed) = (r = embed_ratio(e); r === nothing ? nothing : string(r * 100) * "%")
"Whether the embed is shown in a box keeping its ratio: `WAGTAILEMBEDS_RESPONSIVE_HTML` and a known ratio (Wagtail's `is_responsive`)."
embed_is_responsive(e::Embed) = get(Juango.settings, :WAGTAILEMBEDS_RESPONSIVE_HTML, false) === true && embed_ratio(e) !== nothing
Juango.tattr(e::Embed, ::Val{:ratio}) = embed_ratio(e)
Juango.tattr(e::Embed, ::Val{:ratio_css}) = embed_ratio_css(e)
Juango.tattr(e::Embed, ::Val{:is_responsive}) = embed_is_responsive(e)
