# Password reset ---------------------------------------------------------------------------------------
#
#     path("accounts/", auth_urls())                   # also adds password_reset/, reset/<uidb64>/<token>/ ...

# --- password reset tokens (as Django: invalidated by a password change or a new login) -------------------

const RESET_EPOCH = DateTime(2001, 1, 1)
reset_now() = round(Int, (now(Dates.UTC) - RESET_EPOCH) / Second(1))

function reset_hash(u, ts::Int, secret; key_salt = "juango.passwordreset")
    isempty(string(secret)) && throw(ImproperlyConfigured("The SECRET_KEY setting must not be empty."))
    login = u.last_login === nothing ? "" : Dates.format(u.last_login, "yyyy-mm-ddTHH:MM:SS")
    # (the email as the model's EMAIL_FIELD has it, as Django's _make_hash_value; none without one)
    value = string(u.id, u.password, login, ts, something(user_email(u), ""))
    h = bytes2hex(hmac_sha256(Vector{UInt8}(codeunits(key_salt * string(secret))), Vector{UInt8}(codeunits(value))))
    h[1:2:end]
end

"""
    PasswordResetTokenGenerator(; secret = nothing, secret_fallbacks = nothing, key_salt = "juango.passwordreset", timeout = nothing)
    default_token_generator

Makes and checks password reset tokens (Django's): `make_token(g, user)`, `check_token(g, user, token)`. A token stops
working when the user's password, last login or email changes, or after `timeout` seconds (`nothing`:
PASSWORD_RESET_TIMEOUT). `secret` (`nothing`: SECRET_KEY) signs it; `secret_fallbacks` (`nothing`: SECRET_KEY_FALLBACKS)
are also accepted. The reset views take one as `token_generator`; a value of another type with `make_token` and
`check_token` methods works too.
"""
Base.@kwdef struct PasswordResetTokenGenerator
    secret::Any = nothing
    secret_fallbacks::Any = nothing
    key_salt::String = "juango.passwordreset"
    timeout::Any = nothing
end
const default_token_generator = PasswordResetTokenGenerator()

token_secret(g::PasswordResetTokenGenerator) = something(g.secret, settings.SECRET_KEY)
token_secrets(g::PasswordResetTokenGenerator) =
    vcat(Any[token_secret(g)], collect(Any, something(g.secret_fallbacks, get(settings, :SECRET_KEY_FALLBACKS, String[]))))

"A password reset token for `user` (Django's `token_generator.make_token(user)`)."
make_token(g::PasswordResetTokenGenerator, u; ts = reset_now()) =
    string(ts; base = 36) * "-" * reset_hash(u, ts, token_secret(g); key_salt = g.key_salt)

"Whether `token` is a valid password reset token for `user` (Django's `token_generator.check_token(user, token)`)."
function check_token(g::PasswordResetTokenGenerator, u, token; now = reset_now())
    (u === nothing || !(token isa AbstractString)) && return false
    parts = split(token, '-')
    length(parts) == 2 || return false
    ts = tryparse(Int, parts[1]; base = 36)
    ts === nothing && return false
    any(k -> consteq(string(parts[2]), reset_hash(u, ts, k; key_salt = g.key_salt)), token_secrets(g)) || return false
    now - ts <= something(g.timeout, settings.PASSWORD_RESET_TIMEOUT)
end

"""
    make_reset_token(user; secret = SECRET_KEY) -> String

A one-time password reset token for a user (Django's PasswordResetTokenGenerator). It stops
working when the password changes, the user logs in, the email changes, or after
PASSWORD_RESET_TIMEOUT seconds. (`make_token(default_token_generator, user)`.)
"""
make_reset_token(u; ts = reset_now(), secret = settings.SECRET_KEY) = make_token(PasswordResetTokenGenerator(secret = secret), u; ts = ts)

"""
    check_reset_token(user, token; secret = nothing) -> Bool

Whether a password reset token is valid for the user. Made with `SECRET_KEY` or one of
`SECRET_KEY_FALLBACKS` (or with `secret`, when given).
"""
check_reset_token(u, token; secret = nothing, now = reset_now()) =
    check_token(secret === nothing ? default_token_generator : PasswordResetTokenGenerator(secret = secret, secret_fallbacks = String[]),
                u, token; now = now)

uid_encode(id) = b64url(string(id))
uid_decode(s) = try String(b64url_decode(s)) catch; nothing end

# --- forms and views -----------------------------------------------------------------------------------------

"""
    PasswordResetForm(data = nothing)

Asks for an email address (Django's). Once valid, `save!(form; request, ...)` emails a reset link to each active user
with that address and a usable password (`password_reset_users(email)`), as Django's `form.save(...)`: keywords
`domain_override` (the domain and site name in the email, in place of the current site's), `use_https`,
`token_generator` (`default_token_generator`), `from_email`, `subject_template_name`, `email_template_name`,
`html_email_template_name` (also sends an HTML version), `extra_email_context` and `request`.
"""
@form PasswordResetForm begin
    email = EmailField(max_length = 254, label = "Email")
end

"""
    SetPasswordForm(user, data = nothing)     SetPasswordForm(data = nothing)

A new password twice (Django's). Given the user, the new password must pass AUTH_PASSWORD_VALIDATORS for them, and
`save!(form)` sets and saves it. (Without one, `check_new_password!(form, user)` runs the validators.)
"""
@form SetPasswordForm begin
    new_password1 = CharField(widget = :password, max_length = 4096, label = "New password", strip = false)
    new_password2 = CharField(widget = :password, max_length = 4096, label = "New password confirmation", strip = false)
end
function clean_form(f::Form, ::Val{:SetPasswordForm})
    p1, p2 = get(f.cleaned_data, :new_password1, nothing), get(f.cleaned_data, :new_password2, nothing)
    (p1 === nothing || p2 === nothing) && return
    p1 == p2 || return add_error!(f, :new_password2, gettext("The two password fields didn’t match."))
    # (with the user: their validators, as Django's clean_new_password2)
    f.instance === nothing || foreach(msg -> add_error!(f, :new_password2, msg), validate_password(p2; user = f.instance))
end

"Run the password validators on a valid set-password form's new password, for `user`. Returns whether it passed."
function check_new_password!(form::Form, user)
    form.instance === nothing || return isempty(form.errors)          # (a form given the user validated it already)
    admin = form.name == "AdminPasswordChangeForm"
    p = get(form.cleaned_data, admin ? :password1 : :new_password1, nothing)
    p === nothing && return false
    for msg in validate_password(p; user = user)
        add_error!(form, admin ? :password2 : :new_password2, msg)
    end
    isempty(form.errors)
end

"""
    AdminPasswordChangeForm(user, data = nothing)     AdminPasswordChangeForm(data = nothing)

An administrator setting someone's password (Django's): `password1` and `password2`, which must
match and pass AUTH_PASSWORD_VALIDATORS (for the user, when it's given; else `check_new_password!(form, user)`
runs those). Then `save!(form)` with the user, or `set_password!(user, form.cleaned_data[:password1]); save!(user)`.
"""
@form AdminPasswordChangeForm begin
    password1 = CharField(widget = :password, max_length = 4096, label = "Password", strip = false)
    password2 = CharField(widget = :password, max_length = 4096, label = "Password (again)", strip = false)
end
function clean_form(f::Form, ::Val{:AdminPasswordChangeForm})
    p1, p2 = get(f.cleaned_data, :password1, nothing), get(f.cleaned_data, :password2, nothing)
    (p1 === nothing || p2 === nothing) && return
    p1 == p2 || return add_error!(f, :password2, gettext("The two password fields didn’t match."))
    f.instance === nothing || foreach(msg -> add_error!(f, :password2, msg), validate_password(p2; user = f.instance))
end

"""
    PasswordChangeForm(user, data = nothing)     PasswordChangeForm(data = nothing)

The old password and a new one twice (Django's). Given the user, the old password must be theirs and the new one
pass AUTH_PASSWORD_VALIDATORS, and `save!(form)` sets and saves it.
"""
@form PasswordChangeForm begin
    old_password = CharField(widget = :password, max_length = 4096, label = "Old password", strip = false)
    new_password1 = CharField(widget = :password, max_length = 4096, label = "New password", strip = false)
    new_password2 = CharField(widget = :password, max_length = 4096, label = "New password confirmation", strip = false)
end
clean_form(f::Form, ::Val{:PasswordChangeForm}) = clean_form(f, Val(:SetPasswordForm))
function clean_field(f::Form, ::Val{:PasswordChangeForm}, ::Val{:old_password}, v)
    f.instance === nothing || check_password(f.instance, v) ||
        throw(ValidationError([gettext("Your old password was entered incorrectly. Please enter it again.")]))
    v
end

# (the forms given the user first, as Django's SetPasswordForm(user, data))
SetPasswordForm(user::AbstractBaseUser, data = nothing; kw...) = SetPasswordForm(data; instance = user, kw...)
PasswordChangeForm(user::AbstractBaseUser, data = nothing; kw...) = PasswordChangeForm(data; instance = user, kw...)
AdminPasswordChangeForm(user::AbstractBaseUser, data = nothing; kw...) = AdminPasswordChangeForm(data; instance = user, kw...)

# save!(form) for the password forms given a user: set the password (and save the user unless commit = false)
function form_save!(f::Form, ::Union{Val{:SetPasswordForm},Val{:PasswordChangeForm},Val{:AdminPasswordChangeForm}}; commit = true)
    u = f.instance
    u === nothing && throw(ArgumentError("save!: this $(f.name) wasn't given the user ($(f.name)(user, data))"))
    is_valid(f) || throw(ArgumentError("The password could not be changed because the data didn't validate."))
    set_password!(u, f.cleaned_data[f.name == "AdminPasswordChangeForm" ? :password1 : :new_password1])
    commit && save!(u)
    u
end

"""
    password_reset_users(email)

The users a password reset for `email` goes to (Django's `PasswordResetForm.get_users`): active users of the
AUTH_USER_MODEL with that email address (in its `get_email_field_name` field, in any case) and a usable password.
"""
function password_reset_users(email)
    U = get_user_model()
    ef = get_email_field_name(U)
    e = lowercase(Base.Unicode.normalize(String(email), :NFKC))
    qs = filter(objects(U), Q(Symbol(ef, "__iexact") => email))
    [u for u in qs if user_is_active(u) && has_usable_password(u) && lowercase(Base.Unicode.normalize(string(something(user_email(u), "")), :NFKC)) == e]
end
"The user's email address: their `get_email_field_name` field (nothing for a model without one)."
user_email(u) = (ef = get_email_field_name(typeof(u)); has_user_field(typeof(u), ef) ? getproperty(u, ef) : nothing)

function form_save!(f::Form, ::Val{:PasswordResetForm}; domain_override = nothing,
                    subject_template_name = "registration/password_reset_subject.txt",
                    email_template_name = "registration/password_reset_email.txt", use_https = false,
                    token_generator = default_token_generator, from_email = nothing, request = nothing,
                    html_email_template_name = nothing, extra_email_context = nothing, commit = true)
    is_valid(f) || throw(ArgumentError("The password reset could not be sent because the data didn't validate."))
    if domain_override === nothing
        request === nothing && !is_installed("sites") &&
            throw(ArgumentError("save!(::PasswordResetForm): give the request or domain_override (juango.sites isn't installed)"))
        site = get_current_site(request)
        domain = site.domain
        site_name = is_installed("sites") ? site.name : settings.SITE_NAME
    else
        site_name = domain = string(domain_override)
    end
    for u in password_reset_users(f.cleaned_data[:email])
        uid = uid_encode(u.id)
        to = string(user_email(u))
        ctx = Dict{String,Any}("email" => to, "domain" => domain, "site_name" => site_name, "uid" => uid, "user" => u,
                               "token" => make_token(token_generator, u), "protocol" => use_https ? "https" : "http")
        extra_email_context === nothing || merge!(ctx, Dict{String,Any}(string(k) => v for (k, v) in extra_email_context))
        # (Juango's: the whole link, for the default template)
        path = try reverse_url("password_reset_confirm"; uidb64 = ctx["uid"], token = ctx["token"]) catch; nothing end
        path === nothing || (ctx["reset_url"] = string(ctx["protocol"], "://", ctx["domain"], path))
        subject = replace(strip(render_to_string(subject_template_name, ctx)), r"\s+" => " ")
        html = html_email_template_name === nothing ? nothing : render_to_string(html_email_template_name, ctx)
        send_mail(subject, render_to_string(email_template_name, ctx), from_email, [to]; html_message = html)
    end
    nothing
end

"The form data with its username in NFKC form (Django's UsernameField), the rest as it is."
function normalized_username_data(data, U)
    data === nothing && return data
    k = string(username_field(U))
    v = get(data, k, nothing)
    v isa AbstractString || return data
    n = normalize_username(v)
    n == v && return data
    d = data isa QueryDict ? copy(data) : Dict{String,Any}(string(a) => b for (a, b) in data)
    d isa QueryDict ? (d.data[k] = [n]) : (d[k] = n)
    d
end

"""
    UserCreationForm(data = nothing; fields = [username_field], instance = nothing, kw...)

Django's sign-up form for the `AUTH_USER_MODEL`: its username field (plus any `fields`),
`password1` and `password2`. The passwords must match and pass `AUTH_PASSWORD_VALIDATORS`;
`save!(form)` stores the password hashed. Other keywords go to `ModelForm`.

    form = UserCreationForm(req.POST)
    is_valid(form) && (user = save!(form); login!(req, user; backend = user_loading_backend(user)))
"""
function UserCreationForm(data = nothing; fields = nothing, instance = nothing, kw...)
    U = get_user_model()
    data = normalized_username_data(data, U)
    f = ModelForm(U; data = data, instance = instance, kw...,
                  fields = fields === nothing ? [username_field(U)] : fields)
    for (n, l) in ((:password1, "Password"), (:password2, "Password confirmation"))
        fld = CharField(widget = :password, max_length = 4096, label = l)
        fld.name = n
        push!(f.fields, fld)
    end
    f.fields[end].help_text = "Enter the same password as before, for verification."
    f.fields[end-1].help_text = password_validators_help_text_html()       # (the validators' rules, as Django's)
    f.name = "UserCreationForm"
    f
end
function clean_form(f::Form, ::Val{:UserCreationForm})
    p1, p2 = get(f.cleaned_data, :password1, nothing), get(f.cleaned_data, :password2, nothing)
    (p1 === nothing || p2 === nothing) && return
    p1 == p2 || return add_error!(f, :password2, gettext("The two password fields didn’t match."))
    # validate against the user as entered, so UserAttributeSimilarityValidator sees the username
    u = f.instance === nothing ? f.model() : f.instance
    for (k, v) in f.cleaned_data
        findfield(modelmeta(f.model), k) === nothing || setproperty!(u, k, v)
    end
    foreach(msg -> add_error!(f, :password2, msg), validate_password(p1; user = u))
end
form_save_hook(f::Form, ::Val{:UserCreationForm}, u) = set_password!(u, f.cleaned_data[:password1])

"""
    UserChangeForm(data = nothing; instance, fields = nothing, kw...)

Django's form for editing a user: the `AUTH_USER_MODEL`'s editable fields except the
password, which can only be changed through a password form. `password_summary(user)`
describes the stored hash for display.
"""
function UserChangeForm(data = nothing; instance = nothing, fields = nothing, exclude = Symbol[], kw...)
    U = get_user_model()
    f = ModelForm(U; data = data, instance = instance, fields = fields, exclude = vcat(Symbol.(exclude), :password), kw...)
    f.name = "UserChangeForm"
    f
end

"""
    password_summary(user_or_hash) -> String

A safe description of a stored password hash (algorithm and parameters, never the hash),
like the admin's "Password" line: `"algorithm: pbkdf2_sha256 iterations: 1000000 salt: abc***"`.
"""
function password_summary(x)
    h = x isa AbstractString ? x : string(something(getproperty(x, :password), ""))
    (isempty(h) || startswith(h, "!")) && return "No password set."
    parts = split(h, '$')
    length(parts) < 2 && return "Invalid password format or unknown hashing algorithm."
    algo = parts[1]
    io = IOBuffer()
    print(io, "algorithm: ", algo)
    if startswith(algo, "pbkdf2") && length(parts) == 4
        print(io, " iterations: ", parts[2], " salt: ", mask(parts[3]), " hash: ", mask(parts[4]))
    else
        print(io, " hash: ", mask(parts[end]))
    end
    take_string!(io)
end
mask(s, shown = 6) = (n = min(shown, length(s)); first(s, n) * "*"^max(length(s) - n, 0))

"""
    update_session_auth_hash!(req, user)

Keep the user logged in after changing their password (which otherwise ends their sessions):
store the new password's hash in this session, under a new session key.
"""
function update_session_auth_hash!(req::Request, u::AbstractBaseUser)
    s = req.session
    s isa Session || return
    s.key === nothing || cycle_key!(s)
    req.user isa AbstractBaseUser && req.user.id == u.id && (s["_auth_user_hash"] = session_auth_hash(u))
    nothing
end

"""
The context of an auth view's template: `pairs`, then `extra_context` (a Dict, or a function of the request returning
one), which replaces any of them, as Django's views' `extra_context`.
"""
function auth_view_context(req, extra_context, pairs...)
    ctx = Dict{String,Any}(pairs...)
    extra_context === nothing || merge!(ctx, Dict{String,Any}(string(k) => v for (k, v) in
                                                             (extra_context isa AbstractDict ? extra_context : extra_context(req))))
    ctx
end

"""
    PasswordChangeView(; template = "registration/password_change_form.html", success_url = nothing,
                       form_class = PasswordChangeForm, extra_context = nothing)

For a logged-in user: the old password and the new one twice (checked by
`AUTH_PASSWORD_VALIDATORS`). On success the user stays logged in and goes to `success_url`
(default: the `password_change_done` URL). `form_class(user, data)` makes the form (one that `save!` saves);
the template gets `form` and `title`, and `extra_context`. `template_name` is another name for `template`.
"""
function PasswordChangeView(; template = "registration/password_change_form.html", template_name = nothing, success_url = nothing,
                            form_class = PasswordChangeForm, extra_context = nothing)
    template = something(template_name, template)
    login_required(sensitive_post_parameters(name_view!(function (req::Request; kw...)
        u = req.user
        form = form_class(u, req.method == "POST" ? req.POST : nothing)
        if req.method == "POST" && is_valid(form)
            save!(form)
            update_session_auth_hash!(req, u)
            return HttpResponseRedirect(success_url === nothing ? reverse_url("password_change_done") : resolve_login_url(success_url))
        end
        render(req, template, auth_view_context(req, extra_context, "form" => form, "title" => gettext("Password change")))
    end, "PasswordChangeView")))          # (all POST parameters, as Django's sensitive_post_parameters())
end

"""
    PasswordChangeDoneView(; template = "registration/password_change_done.html", extra_context = nothing)

The page after a successful password change (logged-in users only).
"""
PasswordChangeDoneView(; template = "registration/password_change_done.html", template_name = nothing, extra_context = nothing) =
    login_required(template_page(something(template_name, template), "PasswordChangeDoneView";
                                 title = gettext("Password change successful"), extra_context = extra_context))

"""
    PasswordResetView(; template, email_template, subject_template, html_email_template_name = nothing, from_email = nothing,
                      success_url = nothing, extra_email_context = nothing, form_class = PasswordResetForm,
                      token_generator = default_token_generator, extra_context = nothing)

Asks for an email address and mails a reset link to the active users with that address (as Django's: `form_class(data)`
makes the form, whose `save!(form; ...)` sends the emails; `html_email_template_name` adds an HTML version).
Always continues to the "done" page (or `success_url`), so it doesn't reveal which addresses exist.
`template_name`, `email_template_name` and `subject_template_name` are other names for the template options.
"""
function PasswordResetView(; template = "registration/password_reset_form.html", template_name = nothing,
                           email_template = "registration/password_reset_email.txt", email_template_name = nothing,
                           subject_template = "registration/password_reset_subject.txt", subject_template_name = nothing,
                           html_email_template_name = nothing, from_email = nothing, success_url = nothing,
                           extra_email_context = nothing, form_class = PasswordResetForm,
                           token_generator = default_token_generator, extra_context = nothing)
    template = something(template_name, template)
    email_template = something(email_template_name, email_template)
    subject_template = something(subject_template_name, subject_template)
    name_view!(function (req::Request; kw...)
        form = form_class(req.method == "POST" ? req.POST : nothing)
        if req.method == "POST" && is_valid(form)
            save!(form; use_https = is_secure(req), token_generator = token_generator, from_email = from_email,
                  email_template_name = email_template, subject_template_name = subject_template, request = req,
                  html_email_template_name = html_email_template_name, extra_email_context = extra_email_context)
            # (the default URL only without a success_url: a site may not have it)
            return HttpResponseRedirect(success_url === nothing ? reverse_url("password_reset_done") : resolve_login_url(success_url))
        end
        render(req, template, auth_view_context(req, extra_context, "form" => form, "title" => gettext("Password reset")))
    end, "PasswordResetView")
end

"""
    PasswordResetDoneView(; template = "registration/password_reset_done.html", extra_context = nothing)

The page after the reset email was sent.
"""
PasswordResetDoneView(; template = "registration/password_reset_done.html", template_name = nothing, extra_context = nothing) =
    template_page(something(template_name, template), "PasswordResetDoneView"; title = gettext("Password reset sent"), extra_context = extra_context)

"""
    PasswordResetCompleteView(; template = "registration/password_reset_complete.html", extra_context = nothing)

The page after a new password was set through the emailed link; the template gets `login_url` (LOGIN_URL's).
"""
function PasswordResetCompleteView(; template = "registration/password_reset_complete.html", template_name = nothing, extra_context = nothing)
    template = something(template_name, template)
    name_view!((req::Request; kw...) -> render(req, template,
        auth_view_context(req, extra_context, "title" => gettext("Password reset complete"), "login_url" => resolve_login_url(settings.LOGIN_URL))),
        "PasswordResetCompleteView")
end

"""
    PasswordResetConfirmView(; template = "registration/password_reset_confirm.html", success_url = nothing,
                             post_reset_login = false, post_reset_login_backend = nothing, reset_url_token = "set-password",
                             form_class = SetPasswordForm, token_generator = default_token_generator, extra_context = nothing)

The page behind the emailed link: checks the token (with `token_generator`) and lets the user choose a new
password (`form_class(user, data)`, saved by `save!`). `validlink` is false in the template when the link is
invalid or used.
"""
function PasswordResetConfirmView(; template = "registration/password_reset_confirm.html", template_name = nothing, success_url = nothing,
                                  post_reset_login = false, post_reset_login_backend = nothing, reset_url_token = "set-password",
                                  form_class = SetPasswordForm, token_generator = default_token_generator, extra_context = nothing)
    template = something(template_name, template)
    sensitive_post_parameters(name_view!(function (req::Request; uidb64, token, kw...)
        id = uid_decode(uidb64)
        pk = id === nothing ? nothing : parse_pk(get_user_model(), id)
        u = pk === nothing ? nothing : first(filter(get_user_model(); id = pk))
        invalid() = render(req, template, auth_view_context(req, extra_context, "validlink" => false, "form" => nothing,
                                                            "title" => gettext("Password reset unsuccessful")))
        u === nothing && return invalid()
        # As Django's: the emailed link's token goes into the session and the browser to
        # .../<reset_url_token>/, so the token isn't in the address the page's resources see (Referer)
        s = req.session isa Session ? req.session : nothing
        if token == reset_url_token
            s === nothing && return invalid()
            t = get(s, "_password_reset_token", nothing)
            (t === nothing || !check_token(token_generator, u, t)) && return invalid()
        else
            check_token(token_generator, u, token) || return invalid()
            if s !== nothing
                s["_password_reset_token"] = token
                return HttpResponseRedirect(replace(req.path, token => reset_url_token))
            end
        end
        form = form_class(u, req.method == "POST" ? req.POST : nothing)
        if req.method == "POST" && is_valid(form)
            u = save!(form)
            s === nothing || delete!(s, "_password_reset_token")
            post_reset_login && login!(req, u; backend = post_reset_login_backend)
            return HttpResponseRedirect(success_url === nothing ? reverse_url("password_reset_complete") : resolve_login_url(success_url))
        end
        render(req, template, auth_view_context(req, extra_context, "validlink" => true, "form" => form, "title" => gettext("Enter new password")))
    end, "PasswordResetConfirmView"))     # (all POST parameters, as Django's)
end

"A view that only renders a template (the reset 'done' page), with `title` and `extra_context`."
template_page(template, label; title = nothing, extra_context = nothing) =
    name_view!((req::Request; kw...) -> render(req, template, auth_view_context(req, extra_context, (title === nothing ? () : ("title" => title,))...)), label)
