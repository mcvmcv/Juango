"""
    JuangoCMS

A Wagtail-style CMS for Juango: a tree of pages whose types are models, drafts and revisions, scheduled
publishing, sites and their URLs. Load it next to Juango:

    using Juango, JuangoCMS

add `"cms"` to `INSTALLED_APPS` (it needs "contenttypes", "auth" and "taggit"), migrate, and end the URLconf with
`cms_urls()...`. Page types are multi-table children of `Page`:

    @model struct BlogPage <: Page
        body = TextField(blank = true)
        Meta(template = "blog/blog_page.html")
    end
"""
module JuangoCMS

using Juango
using Dates
using PrecompileTools: @setup_workload, @compile_workload
import Juango:
    all_fields, all_models, App, atomic, attname, base_objects, cache_delete, cache_get, cache_set, Concat, ContentType,
    create, DoesNotExist, exclude, exists, F, get_for_model, get_port, Http404, HttpResponse,
    HttpResponseNotAllowed, ImproperlyConfigured, instance_cache, Index, Model, model_class, modelmeta, move_node!,
    add_child!, delete_node!, get_children, get_descendants, MP_STEPLEN, mp_parent_path, MPNode, NoReverseMatch,
    objects, order_by, parent_accessor, Q, QuerySet, re_path, Request, reverse_url, save!, select_related, send,
    serialize_object, settings, Signal, slugify, Substr, TemplateResponse, timezone_now, update!, ValidationError,
    Value, values_list, full_clean, model_errors, Lower, is_descendant_of, gettext, SafeString, render_to_string, uuid4, clean,
    @abstract_model, get_queryset, CharField, ImageField, IntegerField, PositiveIntegerField, DateTimeField, ForeignKey, value_from_datadict,
    value_omitted_from_data, get_context, get_cache_key   # (pages', blocks' and image filters' methods join Juango's functions of these names)

export # clusters (cluster/*.jl): child objects kept in memory with their parent until it's saved (django-modelcluster)
    ParentalKey, ParentalManyToManyField, no_serialize, Orderable, sort_order_field, ChildRelation, child_relations,
    child_m2m_relations, get_queryset, DeferringRelatedManager, is_deferring, commit!, commit_cluster!, FakeQuerySet,
    ManyToManyTraversalError, NullRelationshipValueEncountered, sort_by_fields!, serializable_data, serializable_fields,
    to_cluster_json, from_serializable_data, model_from_serializable_data, from_cluster_json, copy_child_relation,
    copy_all_child_relations, copy_cluster, ClusterForm, ClusterFormClass, ChildFormSet, ChildFormSetClass,
    clusterform_factory, childformset_factory, transientmodelformset_factory, cluster_form_isa, ClusterTaggableManager,
    ClusterTagManager, cluster_tag_relations,
    Page, Revision, is_page_model, is_page, page_models, get_page_model, get_page_model_string, page_option, is_subpage_model, specific, specific_class,
    SpecificQuerySet, is_specific, defer_streamfields, specific_deferred, streamfield_names,
    allowed_subpage_models, allowed_parent_page_models, creatable_subpage_models, is_creatable, can_exist_under,
    can_create_at, can_move_to, page_template, page_type_display_name, save_page!, clean_page, slug_is_available,
    move_page!, delete_page!, copy_page!, descendant_of, not_descendant_of, child_of, not_child_of, ancestor_of,
    not_ancestor_of, parent_of, not_parent_of, sibling_of, not_sibling_of, not_page, of_type, not_of_type, exact_type,
    not_exact_type, not_live, in_menu, not_in_menu, in_site, first_common_ancestor, descendant_of_q, child_of_q,
    ancestor_of_q, parent_of_q, sibling_of_q, page_q, type_q, exact_type_q, live_q, in_menu_q, root_page_of,
    default_site, find_site, site_root_url, is_site_root, page_url, page_full_url, page_url_parts, page_site,
    RouteResult, route, default_route, default_can_create_at, default_page_url_parts, relative_url, next_siblings, prev_siblings, route_for_request, find_page_for_request, get_context, default_context, serve, serve_view, cms_urls, response_media_types, get_response_media_type, get_vary_headers, default_vary_headers, default_serve,
    serve_chain, get_cache_key_components, page_cache_key, make_wagtail_template_fragment_key, view_restrictions_on_serve, page_revisions, revision_page,
    revision_object, is_latest_revision, previous_revision, next_revision, page_content, with_content_json,
    latest_revision_as_object, save_revision!, publish!, unpublish!, scheduled_revision, approved_schedule, annotate_approved_schedule!, prefetch_workflow_states!,
    status_string, publish_scheduled, purge_revisions, lock_page!, unlock_page!, page_published, page_unpublished, page_slug_changed,
    page_moved, pre_page_move, page_copied,
    # view restrictions (privacy.jl) and aliases (aliases.jl)
    BaseViewRestriction, PageViewRestriction, CollectionViewRestriction, accept_request, mark_as_passed!, get_view_restrictions,
    private_q, public, not_public, private, private_page_options, get_default_privacy_setting, PasswordViewRestrictionForm,
    serve_password_required_response, create_alias!, update_aliases!, convert_alias!, can_set_view_restrictions,
    # locales and translations (i18n.jl; the editor's: admin/i18n.jl; the locales admin: locales/; simple translation: simple_translation/)
    Locale, TranslatableMixin, BootstrapTranslatableMixin, get_content_languages, get_supported_content_language_variant,
    i18n_enabled, get_dummy_request, get_locale_for_language, default_locale, active_locale, locale_display_name,
    is_translatable_model, get_translation_model, get_translatable_models, get_translations, get_translation,
    get_translation_or_none, has_translation, localized, localized_draft, get_default_locale, bootstrap_translatable_model,
    copy_for_translation, copy_for_translation_done, ParentNotTranslatedError, find_available_slug, translation_of,
    not_translation_of, translation_of_q, pre_validate_delete, SimpleTranslation, get_locale_usage, SubmitTranslationForm,
    submit_translation_form,
    # rich text and StreamField (richtext.jl, blocks.jl, streamfield.jl)
    RichText, RichTextField, NoFutureDateValidator, expand_db_html, text_for_indexing, register_link_handler!, register_embed_handler!,
    Block, BlockMeta, BlockValidationError, CharBlock, TextBlock, BlockQuoteBlock, EmailBlock, URLBlock, IntegerBlock,
    FloatBlock, DecimalBlock, RegexBlock, BooleanBlock, DateBlock, TimeBlock, DateTimeBlock, ChoiceBlock,
    MultipleChoiceBlock, RichTextBlock, RawHTMLBlock, PageChooserBlock, StaticBlock, StructBlock, ListBlock, StreamBlock,
    TableBlock, DEFAULT_TABLE_OPTIONS, get_table_options, is_html_renderer, value_for_form, value_from_form, TypedTableBlock, TypedTable,
    typed_table_rows, TypedTableBlockValidationError, clean_deferred, map_child_values,
    StructValue, ListValue, StreamValue, StreamChild, ListChild, BoundBlock, FieldBlock, block_name, block_label,
    block_option, block_type, child_block, to_python, bulk_to_python, get_prep_value, normalize, get_default,
    get_searchable_content, get_api_representation, render_basic, block_template, render_as_block, bound_blocks,
    blocks_by_name, first_block_by_name, raw_data, error_json, block_check_errors, StreamField, stream_block, clean,
    BlockGroup, get_form_layout, block_preview_value, block_preview_context, block_preview_template, block_is_previewable,
    block_description, block_definition_id, grouped_child_blocks, block_summary,
    # StreamField data migrations (blocks_migrations.jl)
    BaseBlockOperation, apply_block_operation, operation_name_fragment, RenameStreamChildrenOperation, RenameStructChildrenOperation,
    RemoveStreamChildrenOperation, RemoveStructChildrenOperation, StreamChildrenToListBlockOperation, StreamChildrenToStreamBlockOperation,
    AlterBlockValueOperation, StreamChildrenToStructBlockOperation, ListChildrenToStructBlockOperation, InvalidBlockDefError,
    formatted_list_children, map_block_value, apply_changes_to_raw_data, MigrateStreamData,
    # the image library (images/*.jl) and its imaging (imaging/*.jl)
    Imaging, Collection, get_root_collection_id, AbstractImage, AbstractRendition, Image, Rendition, get_image_model,
    get_image_model_string, rendition_model, SourceImageIOError, InvalidFilterSpecError, UnknownOutputImageFormatError,
    ImageFilter, ImageTransform, Rect, Vec2, rect_from_point, rect_width, rect_height, rect_size, rect_centroid, round_rect,
    move_to_clamp, move_to_cover, transform_rect, transform_vector, untransform_vector, get_rect, ImageOperation,
    TransformOperation, FilterOperation, DoNothingOperation, FillOperation, MinMaxOperation, WidthHeightOperation,
    ScaleOperation, JPEGQualityOperation, WebPQualityOperation, AvifQualityOperation, FormatOperation,
    BackgroundColorOperation, make_operation, construct_operation, run_operation, vary_fields, register_image_operation!,
    transform_size, resize_transform, crop_transform, expand_spec, filter_operations, get_transform, get_cache_key,
    run_filter, parse_color_string, get_rendition, get_renditions, find_existing_rendition, find_existing_renditions,
    create_rendition, create_renditions, generate_rendition_file, prefetch_renditions, get_rendition_or_not_found,
    get_renditions_or_not_found, img_tag, attrs_dict, ResponsiveImage, Picture, is_portrait, is_landscape, is_svg,
    is_stored_locally, get_file_size, get_file_hash, get_willow_image, image_bytes, get_upload_to, get_focal_point,
    has_focal_point, set_focal_point!, get_suggested_focal_point, default_alt_text, purge_from_cache, construct_cache_key,
    get_rendition_storage, to_svg_safe_spec, clean_filter_for_svg, generate_signature, verify_signature,
    generate_image_url, image_serve_view, image_serve_urls, ImageChooserBlock, ImageBlock, extract_references,
    start_cms_project, AdminDateInput, AdminDateTimeInput, AdminTimeInput, sendfile_response, rendition_progress_bar, renumber_tree_paths!, ImageFormat, AbstractImageFormat, default_image_to_html, register_image_format!, unregister_image_format!, get_image_formats, get_image_format, image_to_html,
    image_to_editor_html, editor_attributes, set_image_file_metadata!,
    # the editor (admin/*.jl): its forms, permissions, hooks, panels, views and URLs
    Whitelister, DbWhitelister, EditorHTMLConverter, DbHTMLConverter, RichTextRemoval, WhitelistRule, LinkTypeRule, EmbedTypeRule, attribute_rule,
    allow_without_attributes, check_url, clean_html, to_database_format, from_database_format, register_richtext_feature!,
    parse_html_tree, value_from_datadict, value_omitted_from_data, BlockWidget, RichTextArea,
    is_deferred_validation, with_deferred_validation, GroupPagePermission, grant_page_permission!, PagePermissionTester,
    page_permissions, can_add_subpage, can_edit, can_delete, can_unpublish, can_publish, can_unschedule, can_lock, can_unlock,
    can_publish_subpage, can_reorder_children, can_move, can_copy, can_copy_to, can_view_revisions, user_has_lock,
    page_locked, user_has_any_page_permission, pages_user_has_any_permission_for, explorable_root_page, explorable_pages,
    register_hook!, unregister_hook!, get_hooks, with_hook, run_hook, Panel, FieldPanel, TitleFieldPanel, MultiFieldPanel,
    FieldRowPanel, ObjectList, TabbedInterface, PublishingPanel, HelpPanel, InlinePanel, MultipleChooserPanel, get_form_options, panel_icon, content_panels, promote_panels, settings_panels,
    model_panels, inline_panels, get_admin_default_ordering, register_form_field_override, SlugInput, TitleSync, is_title_field_panel,
    copy_form_initial, default_copy_form_initial, clean_copy_form!, get_image_base_form, get_document_base_form, AdminComponent, component_template_name, component_context,
    component_media, render_html, AdminTable, AdminTableRow, TableColumn, NumberColumn, TitleColumn, StatusFlagColumn, StatusTagColumn,
    LiveStatusTagColumn, BooleanColumn, DateColumn, UpdatedAtColumn, UserColumn, LocaleColumn, DownloadColumn, RelatedObjectsColumn,
    BulkActionsCheckboxColumn, render_cell_html, render_header_html,
    edit_handler, field_panels, page_form, page_form_valid, AdminFormClass, base_form_class, form_for_user, render_panel, cms_admin_urls, recent_edits, user_has_admin_access, is_preview,
    init_new_page, GroupCollectionPermission, grant_collection_permission!, PermissionPolicy, BlanketPermissionPolicy,
    AuthenticationOnlyPermissionPolicy, ModelPermissionPolicy, OwnershipPermissionPolicy, CollectionPermissionPolicy,
    CollectionOwnershipPermissionPolicy, CollectionManagementPermissionPolicy, user_has_permission, user_has_any_permission,
    users_with_permission, users_with_any_permission, user_has_permission_for_instance, user_has_any_permission_for_instance,
    instances_user_has_permission_for, instances_user_has_any_permission_for, users_with_permission_for_instance,
    users_with_any_permission_for_instance, collections_user_has_permission_for, collections_user_has_any_permission_for,
    image_permission_policy, image_form, save_image_form!, image_upload_error, indented_collection_name,
    # the document library (documents/models.jl, admin/documents.jl)
    AbstractDocument, Document, get_document_model, get_document_model_string, document_served, is_editable_by_user,
    set_document_file_metadata!, document_serve, document_serve_urls, DocumentChooserBlock, document_link_handler,
    document_permission_policy, DocumentFileField, check_document_file_size, document_form, save_document_form!,
    AdminDocumentChooser,
    # redirects (redirects/*.jl, the "cmsredirects" app; its model is JuangoCMS.Redirect)
    RedirectMiddleware, add_redirect,
    # embeds (embeds/*.jl, the "cmsembeds" app: Wagtail's wagtail.embeds)
    Embed, get_embed, embed_to_frontend_html, embed_to_editor_html, EmbedFinder, OEmbedFinder, EmbedException, EmbedNotFoundException,
    EmbedUnsupportedProviderException, EmbedBlock, EmbedValue, EmbedlyFinder, FacebookOEmbedFinder, InstagramOEmbedFinder,
    EmbedlyException, AccessDeniedEmbedlyException, AccessDeniedFacebookOEmbedException, AccessDeniedInstagramOEmbedException,
    # settings (settings/*.jl, the "cmssettings" app: Wagtail's wagtail.contrib.settings)
    BaseSiteSetting, BaseGenericSetting, register_setting, for_site, for_request, load_setting, get_page_url,
    GroupSitePermission, grant_site_permission!, SitePermissionPolicy, sites_user_has_permission_for,
    sites_user_has_any_permission_for, SettingMenuItem, setting_edit_handler, cp_cms_settings, panel_for_user,
    # revisions, drafts, locking and previews for any model (mixins.jl); snippets and the generic model admin (admin/viewsets.jl, admin/snippets.jl)
    RevisionMixin, DraftStateMixin, LockableMixin, LockableRevisionMixin, LockableDraftStateMixin, is_revision_model,
    is_draftstate_model, is_lockable_model, UserbarItem, render_userbar_item, ContentCheckerItem, AbstractContentCheckerItem, axe_configuration, FormState, EditingSession, APIToken, create_api_token!, revoke_api_token!, generate_api_token, validate_api_token_format,
    hash_api_token, cms_api_v3_urls, api_snippet_models, WorkflowStateError, api_base_form_class, cms_api_v3_openapi, user_can_manage_token, get_manageable_token_owners, api_tokens_command, SummaryItem, render_summary_item, summary_item_order,
    is_previewable_model, preview_modes, default_preview_mode, preview_template, preview_sizes, default_preview_size, page_preview_template,
    preview_context, object_revisions, latest_str, register_viewset!, viewset_url, viewset_url_name, register_snippet,
    snippet_models, is_snippet_model, snippet_viewset, SnippetViewSet, create_snippet_permissions!, AdminSnippetChooser,
    SnippetChooserBlock, ListingButton, ButtonWithDropdown, BulkAction, BulkActionView, bulk_actions_for_model, page_filter_search,
    ModelViewSetGroup, register_viewset_group!, register_permission_policy, permission_policy_for, ActionMenuItem,
    HomepagePanel, SearchArea, ButtonWithDropdownFromHook, admin_search_areas, hook_output,
    ReportView, PageReportView, report_view, report_urls, PAGE_REPORT_LIST_EXPORT, PAGE_REPORT_EXPORT_HEADINGS, PageTypeUsage,
    # form pages (forms/*.jl, the "cmsforms" app: Wagtail's wagtail.contrib.forms)
    AbstractFormField, AbstractFormSubmission, FormSubmission, AbstractForm, AbstractEmailForm, FORM_FIELD_CHOICES,
    cautious_slugify, safe_snake_case, get_field_clean_name, get_data, default_get_data, get_form_fields, get_data_fields,
    default_get_data_fields, form_builder, get_form_class, get_form_parameters, get_form, get_landing_page_template,
    get_submission_class, get_submissions, process_form_submission, default_process_form_submission, render_landing_page,
    default_render_landing_page, form_serve, admin_send_mail, send_form_mail, render_email, get_form_types,
    get_forms_for_user, is_form_page_model, AbstractFormBuilder, FormBuilder, FormPageFormClass, create_field, formfields,
    get_field_options, get_formatted_field_choices, get_formatted_field_initial, form_page, form_user, FormSubmissionsPanel,
    form_page_form_clean, page_form_clean, SubmissionsListView, get_submissions_list_view_class, validate_to_address,
    # search (search/*.jl, the "cmssearch" app for the database's own full-text search: Wagtail's wagtail.search)
    search, PlainText, Phrase, Fuzzy, Boost, MatchAll, MATCH_ALL, MATCH_NONE, SearchField, AutocompleteField, FilterField,
    RelatedFields, search_fields, search_auto_update, get_search_backend, parse_query_string, annotate_score, SearchResults, class_is_indexed,
    get_indexed_objects, update_index, optimize_search_index,
    # search promotions (search_promotions/*.jl, the "cmssearchpromotions" app: Wagtail's wagtail.contrib.search_promotions)
    SearchPromotion, QueryDailyHits, get_promotion_query, query_hits, add_query_hit!, most_popular_queries, get_search_promotions,
    searchpromotions_garbage_collect,
    # the audit log (audit_log.jl: Wagtail's ModelLogEntry, PageLogEntry and wagtail.log_actions)
    BaseLogEntry, ModelLogEntry, PageLogEntry, LogActionRegistry, LogFormatter, LogContext, log_action, log_entry!, with_log_context,
    active_log_context, register_log_action!, register_log_model!, log_action_choices, log_action_exists, log_action_label,
    log_formatter, format_log_message, format_log_comment, log_model_for_model, log_entry_models, get_logs_for_instance,
    log_entries_for_instance, log_entries_for_model, log_entries_for_user, log_entries_viewable_by_user, log_entry_actions,
    log_entry_users, log_entry_user_ids, log_entry_content_type_ids, filter_log_entries_on_content_type, log_entries_with_instances,
    latest_by_uuid_and_action, latest_uuid_for_user_revision_action, log_entry_message, log_entry_comment,
    log_entry_user_display_name, log_entry_object_verbose_name, log_entry_object_id, render_timestamp

# the Meta(...) options of JuangoCMS's models (a page type's, as Wagtail's class attributes; a setting's select_related;
# a cluster child's sort_order_field): other options are refused (Juango's #487)
Juango.register_meta_options!(@__MODULE__, :template, :ajax_template, :context_object_name, :subpage_types, :parent_page_types,
    :is_creatable, :max_count, :max_count_per_parent, :page_description, :allowed_http_methods, :exclude_fields_in_copy,
    :private_page_options, :password_required_template, :response_media_types, :admin_default_ordering, :landing_page_template, :admin_form_fields, :select_related,
    :sort_order_field)

include("imaging/Imaging.jl")
include("images/odict.jl")
include("cluster/queryset.jl")
include("cluster/fields.jl")
include("cluster/tags.jl")
include("cluster/serialize.jl")
include("cluster/forms.jl")
include("pages.jl")
include("specific_queryset.jl")                    # (specific(qs): a lazy SpecificQuerySet, Wagtail's .specific())
include("revisions.jl")
include("aliases.jl")
include("i18n.jl")
include("mixins.jl")
include("audit_log.jl")
include("workflows.jl")
# moderation workflows (workflows.jl: Wagtail's wagtail.models.workflows)
export Workflow, CMSTask, GroupApprovalTask, WorkflowTask, WorkflowPage, WorkflowContentType, WorkflowState, TaskState,
    is_workflow_model, get_default_workflow, get_workflow, has_workflow, workflow_states, active_workflow_states, task_states_for,
    workflow_in_progress, current_workflow_state, current_workflow_task_state, current_workflow_task, workflow_lock, AbstractWorkflowLock, WorkflowLock, lock_class, lock_message, lock_for_user,
    workflow_tasks_list, task_workflows, task_active_workflows, start_workflow!, deactivate_workflow!, workflow_page_pages,
    all_workflow_pages, resume_workflow!, user_can_cancel, update_workflow!, successful_task_states, get_next_task,
    is_at_final_task, cancel_workflow!, finish_workflow!, publish_workflow_state, copy_approved_task_states_to_revision!,
    workflow_state_revisions, all_tasks_with_status, all_tasks_with_state, task_state_model, task_description, task_models,
    start_task!, default_start_task!, on_action!, user_can_access_editor, locked_for_user, user_can_lock, user_can_unlock,
    get_actions, get_template_for_action, get_form_for_action, task_state_comment_form, get_task_states_user_can_moderate, task_states_reviewable_by, deactivate_task!,
    approve_task!, reject_task!, cancel_task!, task_type_started_at, copy_task_state, get_comment, workflow_approved,
    workflow_rejected, workflow_cancelled, workflow_submitted, task_approved, task_rejected, task_submitted, task_cancelled,
    notification_enabled
include("richtext.jl")
include("blocks.jl")
include("streamfield.jl")
include("blocks_migrations.jl")                      # (StreamField data migrations: Wagtail's wagtail.blocks.migrations)
include("comments.jl")
include("user_profile.jl")
# comments on pages (comments.jl: Wagtail's Comment, CommentReply and PageSubscription; the editor's: admin/comments.jl)
export Comment, CommentReply, PageSubscription, COMMENTS_RELATION_NAME, log_comment!, get_block_by_content_path,
    has_valid_contentpath, comments_enabled, CommentPanel, comment_formset, serialize_comments, show_comments_toggle
include("images/rect.jl")
include("images/operations.jl")
include("images/svg.jl")
include("images/models.jl")
include("images/tags.jl")
include("images/blocks.jl")
include("documents/models.jl")
include("commands.jl")
include("project_template.jl")
include("privacy.jl")
include("admin/editor_html.jl")
include("admin/block_forms.jl")
include("table_block/blocks.jl")                    # (TableBlock and TypedTableBlock: wagtail.contrib.table_block, typed_table_block)
include("admin/permissions.jl")
include("admin/policies.jl")
include("admin/hooks.jl")
include("admin/menu.jl")
include("admin/panels.jl")
include("admin/comments.jl")
include("admin/views.jl")
include("admin/block_previews.jl")                     # (the block picker's previews: Wagtail's StreamFieldBlockPreview)
include("admin/icons.jl")                            # (the admin's icon sprite, {% icon %} and register_icons)
include("admin/explorer.jl")
include("admin/choose_parent.jl")                     # (the parent page chooser of a page type: Wagtail's ChooseParentView)
include("admin/i18n.jl")
include("admin/privacy.jl")
include("admin/images.jl")
include("admin/documents.jl")
include("admin/widgets.jl")
# the chooser widgets for model fields (admin/widgets.jl)
export AdminPageChooser, AdminImageChooser, PageChooserPanel, chooser_js_options, chooser_instance
include("admin/tags.jl")                              # (the editor's tag field and its autocomplete: AdminTagWidget)
export AdminTagWidget, AdminTagField
include("admin/collections.jl")
# the collections admin (admin/collections.jl)
export collection_permission_policy, collection_form, SelectWithDisabledOptions, collection_contents
include("redirects/models.jl")
include("redirects/middleware.jl")
include("redirects/signal_handlers.jl")
include("redirects/imports.jl")
include("redirects/admin.jl")
include("redirects/app.jl")
include("embeds/oembed_providers.jl")                 # embeds (embeds/*.jl, the "cmsembeds" app: Wagtail's wagtail.embeds)
include("embeds/models.jl")
include("embeds/finders.jl")
include("embeds/embeds.jl")
include("embeds/blocks.jl")
include("embeds/admin.jl")
include("embeds/app.jl")
include("admin/viewsets.jl")
include("admin/viewset_features.jl")
include("admin/admin_hooks.jl")                       # (the admin's extension hooks: action menu, dashboard panels, search areas ...)
include("admin/page_viewsets.jl")                     # (PageListingViewSet and PageViewSet: page listings of a type)
include("admin/tables.jl")                            # (the generic UI components: AdminComponent, AdminTable and its typed columns)
export PageViewSet, PageListingViewSet, register_page_viewset!, unregister_page_viewset!, page_listing_columns, page_viewset_for_type
include("admin/snippets.jl")
include("reference_index.jl")
# the reference index (reference_index.jl: Wagtail's wagtail.models.reference_index)
export ReferenceIndex, ReferenceGroups, reference_index_ignore, reference_index_ignore!, model_is_indexable, is_indexed,
    register_reference_index_model!,
    is_reference_tracked, extract_references_from_object, extract_references_from_rich_text, register_rich_text_reference_extractor!,
    content_path_hash, create_or_update_for_object, remove_for_object, remove_references_to, get_references_for_object,
    get_references_to, get_references_to_in_bulk, get_count_references_to_in_bulk, group_by_source_object,
    group_by_source_object_in_bulk, get_grouped_references_to, get_grouped_references_to_in_bulk, usage_count,
    usage_count_annotation, describe_source_field, describe_on_delete, reference_model_name, reference_source_field,
    reference_related_field, reference_on_delete, disable_reference_index_auto_update, rebuild_references_index,
    show_references_index
include("admin/url_finder.jl")
include("admin/usage.jl")
include("admin/admin_viewsets.jl")                    # (custom admin views as viewsets, ViewSetGroup and ChooserViewSet)
# custom admin views as viewsets and a chooser for any model (admin/admin_viewsets.jl)
export BaseAdminViewSet, AdminViewSet, ViewSetGroup, register_admin_viewset!, get_urlpatterns, viewset_url_prefix, viewset_url_namespace,
    ChooserViewSet, AdminChooserWidget, widget_class, chooser_widget, ChooserBlock, get_block_class
# the admin URL finder (admin/url_finder.jl) and usage views (admin/usage.jl)
export AdminURLFinder, ModelAdminURLFinder, PageAdminURLFinder, NullAdminURLFinder, register_admin_url_finder, get_edit_url,
    usage_rows, render_usage_view, usage_summary
# the sidebar's menus (admin/menu.jl)
export Menu, MenuItem, SubmenuMenuItem, DismissibleMenuItem, DismissibleSubmenuMenuItem, AdminOnlyMenuItem, menu_items_for_request
include("admin/bulk_actions.jl")
include("admin/autosave.jl")
include("admin/form_state.jl")                        # (the editors' preview data: Wagtail's FormState)
include("admin/previews.jl")
include("admin/userbar.jl")
include("admin/content_checker.jl")                   # (the userbar's "Checks" and the checks side panel)
include("admin/site_summary.jl")
include("admin/compare.jl")
include("admin/history.jl")
include("admin/reports.jl")                           # (ReportView and the locked pages, aging pages and page types usage reports)
include("admin/workflows.jl")
include("admin/editing_sessions.jl")                  # (who else has an editor open: Wagtail's EditingSession)
include("settings/models.jl")
include("settings/templates.jl")
include("settings/admin.jl")
include("settings/app.jl")
include("admin/users.jl")
include("admin/account.jl")
# users and groups in the editor (admin/users.jl)
export register_users_admin!, register_permission_order, cms_group_form, cms_user_form, GroupPermissionPanel, panel_is_valid, panel_save!, panel_html
include("forms/models.jl")
include("forms/builder.jl")
include("forms/admin.jl")
include("forms/app.jl")
include("search/query.jl")
include("search/index.jl")
include("search/backends.jl")
include("search/models.jl")
include("search/database.jl")
include("search/cms.jl")
include("search/app.jl")
include("search_promotions/models.jl")
include("search_promotions/admin.jl")
include("search_promotions/app.jl")
include("locales/admin.jl")
include("locales/app.jl")
include("simple_translation/models.jl")
include("simple_translation/admin.jl")
include("simple_translation/app.jl")
include("routable_page/models.jl")
include("routable_page/app.jl")
# routable pages (routable_page/*.jl, the "cmsroutablepage" app: Wagtail's wagtail.contrib.routable_page)
export routable_routes, is_routable_page, is_routable_page_model, routable_render, get_subpage_urls, SubpageMatch,
    resolve_subpage, reverse_subpage, routable_route, routable_resolver_match
include("frontend_cache/backends.jl")
include("frontend_cache/utils.jl")
include("frontend_cache/app.jl")
# the frontend cache (frontend_cache/*.jl, the "cmsfrontendcache" app: Wagtail's wagtail.contrib.frontend_cache)
export FrontendCacheBackend, HTTPBackend, CloudflareBackend, CloudfrontBackend, AzureCdnBackend, AzureFrontDoorBackend, get_backends,
    purge_url_from_cache, purge_urls_from_cache, purge_page_from_cache, purge_pages_from_cache, PurgeBatch, add_url!, add_urls!,
    add_page!, add_pages!, purge!, get_cached_paths
include("sitemaps/sitemaps.jl")
# the sitemaps app, "cmssitemaps" (sitemaps/sitemaps.jl: Wagtail's wagtail.contrib.sitemaps)
export get_sitemap_urls, default_sitemap_urls, sitemap_pages, cms_sitemap, cms_sitemap_urls
# users' profiles and the account page (user_profile.jl, admin/account.jl)
export UserProfile, get_user_profile, user_avatar_url, get_gravatar_url, preferred_language, profile_time_zone, AccountPanel
include("api/utils.jl")
include("api/markdown.jl")
include("api/serializers.jl")
include("api/filters.jl")
include("api/views.jl")
include("api/admin.jl")
include("api/app.jl")
include("api/snippets_v3.jl")                         # (the v3 snippets API, with bearer tokens: Wagtail's wagtail/snippets/api/v3)
include("api/v3_forms.jl")                            # (the v3 API's writes: Wagtail's wagtail/api/v3/form_data.py)
include("api/pages_v3.jl")                            # (the v3 pages endpoints)
include("api/media_v3.jl")                            # (the v3 images and documents endpoints)
include("api/openapi_v3.jl")                          # (the v3 API's OpenAPI schema and docs)
include("api/misc_v3.jl")                             # (the v3 whoami, schema, sites, locales and redirects endpoints)
include("admin/api_tokens.jl")                        # (the editor's API tokens: Wagtail's wagtail.users.views.api_tokens)
include("testing.jl")                                 # (test helpers for page types: Wagtail's wagtail.test.utils)
# test helpers for a project's page types (testing.jl: Wagtail's WagtailPageTestCase and wagtail.test.utils.form_data)
export assert_can_create_at, assert_can_not_create_at, assert_can_create, assert_allowed_subpage_types, assert_allowed_parent_page_types,
    assert_page_is_routable, assert_page_is_renderable, assert_page_is_editable, assert_page_is_previewable,
    nested_form_data, streamfield, inline_formset, rich_text, querydict_from_html
# the REST API (api/*.jl, the "cmsapi" app: Wagtail's wagtail.api.v2)
export APISessionAuthentication, APITokenAuthentication, APIAllowAny, APIIsAuthenticated, APIIsAdminUser, api_authentication_classes, api_permission_classes
export WagtailAPIRouter, register_endpoint!, get_model_endpoint, api_router_urls, BaseAPIViewSet, PagesAPIViewSet, ImagesAPIViewSet,
    DocumentsAPIViewSet, APIView, APIField, api_fields, api_meta_fields, APISerializerField, ImageRenditionField, BadRequestError,
    parse_fields_parameter, parse_boolean, get_base_url, get_full_url, markdown_from_database_format, serialize_rich_text,
    markdown_to_database_format, MarkdownConverter, MarkdownParseError, api_prefetch_field!, parse_rich_text_input,
    convert_rich_text_input, sanitize_db_html, RichTextFormatError,
    # the admin API (api/admin.jl: Wagtail's wagtail.admin.api and its v3 explorer endpoint)
    PagesAdminAPIViewSet, ImagesAdminAPIViewSet, DocumentsAdminAPIViewSet, AdminPageSerializer, AdminImageSerializer, admin_api_router

# --- the app ---------------------------------------------------------------------------------------------------------

function cms_ready()
    connect_cluster_receiver!()
    Juango.connect!(Juango.pre_save, set_locale_on_new_instance; dispatch_uid = "cms_set_locale_on_new_instance")
    Juango.connect!(pre_validate_delete, reassign_root_page_locale_on_delete; sender = Locale, dispatch_uid = "cms_reassign_root_page_locale")
    Juango.connect!(Juango.pre_save, page_pre_save; dispatch_uid = "cms_page_pre_save")
    Juango.connect!(Juango.post_save, page_post_save; dispatch_uid = "cms_page_post_save")
    clear_cache(sender; kw...) = clear_site_root_paths_cache!()
    Juango.connect!(Juango.post_save, clear_cache; sender = Site, dispatch_uid = "cms_site_saved")
    Juango.connect!(Juango.post_delete, clear_cache; sender = Site, dispatch_uid = "cms_site_deleted")
    register_image_signal_handlers!(get_image_model())
    register_document_signal_handlers!(get_document_model())
    # (snippets: their revisions go with them, their extra permissions after migrating, the sidebar's Snippets item)
    Juango.connect!(Juango.post_delete, delete_object_revisions; dispatch_uid = "cms_object_revisions_deleted")
    Juango.connect!(Juango.post_migrate, snippet_permissions_post_migrate; dispatch_uid = "cms_snippet_permissions")
    connect_audit_log_receivers!()                    # (audit_log.jl)
    connect_workflow_receivers!()                     # (workflows.jl)
    connect_reference_index_receivers!()              # (reference_index.jl)
    register_reference_index_commands!()
    register_revision_commands!()                     # (revisions.jl: purge_revisions)
    register_cms_commands!()                          # (commands.jl: fixtree, move_pages, wagtail_update_image_renditions)
    register_builtin_menu_items!()                    # (admin/menu.jl: Pages, Images, Documents)
    register_collections_admin!()                     # (admin/collections.jl: its Settings menu item and describe_collection_contents hooks)
    register_api_tokens_admin!()                      # (admin/api_tokens.jl: the API tokens menu item, log actions and command)
    register_users_admin!()                           # (admin/users.jl: the Users and Groups menu items, permissions and group permission panels)
    any(f -> f === snippets_menu_item, get_hooks("register_admin_menu_item")) || register_hook!(snippets_menu_item, "register_admin_menu_item"; order = 500)
    for (f, order) in ((workflows_menu_item, 100), (workflow_tasks_menu_item, 150))   # (admin/workflows.jl: under Settings, as Wagtail's)
        any(g -> g === f, get_hooks("register_settings_menu_item")) || register_hook!(f, "register_settings_menu_item"; order = order)
    end
    Juango.register_command!("publish_scheduled"; help = "Publish and unpublish the pages scheduled to go live or expire",
                             arguments = [Juango.arg("--dryrun"; action = :store_true, help = "Show what would be done, without doing it")]) do opts
        publish_scheduled(; dryrun = opts.dryrun, io = Juango.cmd_stdout())
    end
    nothing
end

"JuangoCMS's app (Wagtail's wagtailcore): pages, sites and revisions, their migrations (../migrations) and templates."
const CMS_APP = App("cms"; name = "juangocms", verbose_name = "CMS", path = dirname(@__DIR__),
                    requires = ["contenttypes", "auth", "taggit"], ready = cms_ready)

# --- template tags: {% load cms_tags %} (Wagtail's wagtailcore_tags) --------------------------------------------

request_of(ctx) = (r = ctx["request"]; r isa Request ? r : nothing)

# {% pageurl page %}: the page's URL from the current site; {% pageurl page fallback="name" %}
function pageurl_tag(ctx, page; fallback = nothing)
    page === nothing && fallback !== nothing && return reverse_url(fallback)
    page isa Model || throw(ArgumentError("pageurl tag expected a Page object, got $(repr(page))"))
    something(page_url(page, request_of(ctx)), "")
end
function fullpageurl_tag(ctx, page; fallback = nothing)
    page === nothing && fallback !== nothing && return reverse_url(fallback)
    something(page_full_url(page, request_of(ctx)), "")
end
# {% slugurl "about" %}: the URL of the page with this slug, on the current site first
function slugurl_tag(ctx, slug)
    req = request_of(ctx)
    site = req === nothing ? nothing : find_site(req)
    p = site === nothing ? nothing : first(filter(in_site(objects(Page), site); slug = slug))
    p === nothing && (p = first(filter(objects(Page); slug = slug)))
    p === nothing ? nothing : page_url(p, req)
end

# {% include_block value [with name=value ...] [only] %}: a block value rendered by its block with the page's context
# (or only the given variables); any other value as escaped text (Wagtail's include_block).
struct IncludeBlockNode <: Juango.Node
    value::Juango.FilterExpr
    extra::Vector{Tuple{String,Juango.FilterExpr}}
    only::Bool
end
function parse_include_block(p, t)
    bits = Juango.split_contents(t.contents)
    length(bits) >= 2 || throw(Juango.TemplateSyntaxError("include_block tag requires an argument"))
    rest = bits[3:end]
    only = !isempty(rest) && rest[end] == "only"
    only && pop!(rest)
    extra = Tuple{String,Juango.FilterExpr}[]
    if !isempty(rest)
        rest[1] == "with" || throw(Juango.TemplateSyntaxError("expected 'with' in include_block tag"))
        extra = Juango.parse_kwargs(rest[2:end])
    end
    IncludeBlockNode(Juango.parse_filter_expr(bits[2]), extra, only)
end
function Juango.render!(io::IO, n::IncludeBlockNode, ctx::Juango.Context)
    v = Juango.eval_fe(n.value, ctx)
    d = Dict{String,Any}()
    if !n.only
        for layer in ctx.stack
            merge!(d, layer)
        end
    end
    ctx.request === nothing || (d["request"] = ctx.request)
    for (k, fe) in n.extra
        d[k] = Juango.eval_fe(fe, ctx)
    end
    if is_block_value(v)
        out = render_as_block(v; context = d)
        write(io, out isa SafeString ? out.s : ctx.autoescape ? Juango.escape_html(string(out)) : string(out))
    else
        write(io, ctx.autoescape ? Juango.conditional_escape(v) : Juango.display_string(v))
    end
    nothing
end

# {% wagtail_site as site %}: the request's site (nothing without a request), as Wagtail's
wagtail_site_tag(ctx) = (req = request_of(ctx); req === nothing ? nothing : find_site(req))

# --- {% load wagtail_cache %}: {% wagtailcache %} and {% wagtailpagecache %} (Wagtail's wagtail_cache) --------------

"""
`{% wagtailcache timeout name [vary_on...] [using="cache"] %}...{% endwagtailcache %}`: Juango's `{% cache %}`, skipped
(the content rendered every time) in the editor's preview and without a request. `{% wagtailpagecache %}` varies on
the context's `page` (its `page.cache_key`) and the request's site too.
"""
struct WagtailCacheNode <: Juango.Node
    cache::Juango.CacheNode
    page::Bool
end
Juango.child_nodelists(n::WagtailCacheNode) = (n.cache.nodes,)

"The context variable `{% wagtailpagecache %}` puts the site in while it renders (Wagtail's CACHE_SITE_TEMPLATE_VAR)."
const CACHE_SITE_TEMPLATE_VAR = "wagtail_page_cache_site"

function parse_wagtail_cache(p, t, name::String, page::Bool)
    bits = Juango.split_contents(t.contents)
    length(bits) >= 3 || Juango.tsyntax(p, "'$name' tag requires at least 2 arguments.")
    nodes = first(Juango.parse_nodes(p, ["end" * name]))
    alias = nothing
    if length(bits) > 3 && startswith(bits[end], "using=")
        alias = Juango.parse_filter_expr(bits[end][7:end])
        bits = bits[1:end-1]
    end
    vary = Any[Juango.parse_filter_expr(b) for b in bits[4:end]]
    page && push!(vary, Juango.parse_filter_expr("page.cache_key"), Juango.parse_filter_expr(CACHE_SITE_TEMPLATE_VAR * ".pk"))
    WagtailCacheNode(Juango.CacheNode(Juango.parse_filter_expr(bits[2]), strip(bits[3], ['"', '\'']), vary, nodes, alias), page)
end

function Juango.render!(io::IO, n::WagtailCacheNode, ctx::Juango.Context)
    req = ctx.request isa Request ? ctx.request : request_of(ctx)
    # (no request: it can't tell whether this is a preview, so the cache is bypassed to be safe)
    (req === nothing || is_preview(req)) && return Juango.render_nodes(io, n.cache.nodes, ctx)
    n.page || return Juango.render!(io, n.cache, ctx)
    ctx["page"] === Juango.UNDEF && throw(KeyError("page"))
    Juango.with_scope(() -> Juango.render!(io, n.cache, ctx), ctx, Dict{String,Any}(CACHE_SITE_TEMPLATE_VAR => find_site(req)))
end

"""
    make_wagtail_template_fragment_key(name, page, site, vary_on = []) -> String

The cache key of a `{% wagtailpagecache %}` fragment (Wagtail's): `make_template_fragment_key` varying on `vary_on`,
the page's `page_cache_key` and the site's id, to delete it when its data changes.
"""
make_wagtail_template_fragment_key(name, @nospecialize(page), site, vary_on = []) =
    Juango.make_template_fragment_key(name, Any[vary_on..., page_cache_key(page), site.id])

"The template library `wagtail_cache`: `{% wagtailcache %}` and `{% wagtailpagecache %}`."
function cms_cache_tag_library()
    lib = Juango.TagLibrary("wagtail_cache")
    Juango.tag!(lib, "wagtailcache", (p, t) -> parse_wagtail_cache(p, t, "wagtailcache", false))
    Juango.tag!(lib, "wagtailpagecache", (p, t) -> parse_wagtail_cache(p, t, "wagtailpagecache", true))
    lib
end

function cms_tag_library()
    lib = Juango.TagLibrary("cms_tags")
    Juango.simple_tag!(pageurl_tag, lib, "pageurl"; takes_context = true)
    Juango.simple_tag!(fullpageurl_tag, lib, "fullpageurl"; takes_context = true)
    Juango.simple_tag!(slugurl_tag, lib, "slugurl"; takes_context = true)
    Juango.simple_tag!(wagtailuserbar_tag, lib, "wagtailuserbar"; takes_context = true)     # (admin/userbar.jl)
    Juango.simple_tag!(wagtail_site_tag, lib, "wagtail_site"; takes_context = true)
    Juango.tag!(lib, "include_block", parse_include_block)
    filter!(lib, "richtext", richtext_filter; is_safe = true)
    lib
end

include("precompile.jl")

function __init__()
    Juango.register_package!(@__MODULE__)
    connect_cluster_receiver!()
    register_cluster_checks!()
    register_panel_checks!()
    register_translatable_checks!()
    register_response_media_types_check!()                                # (pages.jl)
    register_page_model_check!()                                          # (pages.jl: WAGTAIL_PAGE_MODEL)
    Juango.register_field_kind!(:streamfield)
    register_link_handler!("page", page_link_handler)
    register_link_handler!("document", document_link_handler)
    register_embed_handler!("image", image_embed_handler)
    register_default_image_formats!()
    register_default_richtext_features!()
    register_default_reference_extractors!()          # (reference_index.jl)
    register_hook!(register_core_log_actions, "register_log_actions")      # (audit_log.jl)
    init_redirects!()
    init_embeds!()                                                        # (embeds/app.jl)
    init_settings!()
    init_forms!()
    init_search!()
    init_search_promotions!()                                             # (search_promotions/app.jl)
    init_simple_translation!()
    init_routable_page!()                                                 # (routable_page/app.jl)
    init_frontend_cache!()                                                # (frontend_cache/app.jl)
    init_api!()                                                           # (api/app.jl)
    init_bulk_actions!()                                                  # (admin/bulk_actions.jl)
    cms_tag_library()
    cms_cache_tag_library()
    any(g -> g === view_restrictions_on_serve, get_hooks("on_serve_page")) || register_hook!(view_restrictions_on_serve, "on_serve_page")   # (privacy.jl)
    table_block_tag_library()                                             # (table_block/blocks.jl)
    cms_userbar_tag_library()
    cms_admin_tag_library()                                               # (admin/icons.jl)
    register_hook!(register_default_icons, "register_icons")
    cms_image_tag_library()
    cms_settings_tag_library()
    nothing
end

end # module
