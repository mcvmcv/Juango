# Proxy models' permissions under their own content type, as Django's since 2.2 (its auth migration
# 0011_update_proxy_permissions; Juango #522): permissions made before under the concrete model's content type move
# to the proxy's. Backwards they move back.
using Juango.Migrations

Migration(
    dependencies = [("auth", "0002_blank_auto_now_state"), ("contenttypes", "0001_initial")],
    operations = [
        RunJulia(() -> Juango.update_proxy_permissions!(), () -> Juango.update_proxy_permissions!(reverse = true)),
    ],
)
