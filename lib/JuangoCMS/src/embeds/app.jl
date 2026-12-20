# The embeds' app, "cmsembeds" (Wagtail's wagtailembeds): the Embed table and its migrations (embeds/migrations/).

"JuangoCMS's embeds app (Wagtail's wagtail.embeds): install it as \"cmsembeds\" next to \"cms\"."
const CMS_EMBEDS_APP = App("cmsembeds"; name = "juangocms.embeds", verbose_name = "Embeds", path = @__DIR__, requires = ["cms"],
                           settings = Dict(:WAGTAILEMBEDS_RESPONSIVE_HTML => false))

"Run from JuangoCMS's `__init__`: the media embeds' rich text handler, the {% embed %} tag."
function init_embeds!()
    push!(Juango.INSTALL_GATED_LABELS, "cmsembeds")           # (no table until installed)
    register_embed_handler!("media", media_embed_handler)
    cms_embeds_tag_library()
    Juango.register_command!(purge_embeds_command, "purge_embeds"; help = "Deletes all of the Embed model objects")
    nothing
end
