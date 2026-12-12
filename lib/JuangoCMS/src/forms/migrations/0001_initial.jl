# The form submissions (Wagtail's wagtailforms FormSubmission).
using Juango.Migrations

Migration(
    dependencies = [("cms", "0001_initial")],
    operations = [
        CreateModel("cmsforms_formsubmission"; model = "FormSubmission", columns = [
            Column("form_data", :json),
            Column("page_id", :fk; index = true, references = "cms_page"),
            Column("submit_time", :datetime),
        ]),
    ],
)
