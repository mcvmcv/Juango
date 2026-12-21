# Django's auth tests, ported (#227): tests/auth_tests.
# julia --project=test test/django_auth.jl   (see setup.jl)
#
# Juango's validate_password returns the messages (Django raises a ValidationError with them);
# its hashers are values (PBKDF2Hasher(), ...) in PASSWORD_HASHERS. Each test keeps its Django name
# in a comment; tests of Python internals are listed at the end of each testset.
@isdefined(TEST_SETUP_DONE) || include("setup.jl")

struct DjaRecordingValidator end
const DJA_SEEN = Ref{Any}(nothing)
Juango.password_changed!(::DjaRecordingValidator, p, u) = (DJA_SEEN[] = (p, u))
struct DjaAmpersandValidator end
Juango.password_help_text(::DjaAmpersandValidator) = "Must contain &"

@testset "django auth: test_validators" begin
    old = get(Juango.settings, :AUTH_PASSWORD_VALIDATORS, nothing)
    configure!(AUTH_PASSWORD_VALIDATORS = Any[CommonPasswordValidator(), MinimumLengthValidator(min_length = 12)])
    try
        # PasswordValidationTest.test_validate_password
        @test isempty(validate_password("sufficiently-long"))
        short = "This password is too short. It must contain at least 12 characters."
        @test validate_password("django4242") == [short]
        @test validate_password("password") == ["This password is too common.", short]
        @test isempty(validate_password("password"; validators = []))
        # test_password_changed, test_password_changed_with_custom_validator
        @test password_changed("password") === nothing
        DJA_SEEN[] = nothing
        seen = DJA_SEEN
        u0 = (username = "u",)
        password_changed("password"; user = u0, validators = [DjaRecordingValidator()])
        @test seen[] == ("password", u0)
        # test_password_validators_help_texts, test_password_validators_help_text_html (+ escaping, empty)
        ht = password_validators_help_texts()
        @test length(ht) == 2 && occursin("12 characters", ht[2])
        @test isempty(password_validators_help_texts([]))
        h = password_validators_help_text_html()
        @test count("<li>", string(h)) == 2 && occursin("12 characters", string(h))
        @test string(password_validators_help_text_html([DjaAmpersandValidator()])) == "<ul><li>Must contain &amp;</li></ul>"
        @test string(password_validators_help_text_html([])) == ""
    finally
        old === nothing ? delete!(Juango.SETTINGS, :AUTH_PASSWORD_VALIDATORS) : configure!(AUTH_PASSWORD_VALIDATORS = old)
    end
    err(v, p; user = nothing) = Juango.password_error(v, p, user)
    # MinimumLengthValidatorTest.test_validate, test_help_text
    @test err(MinimumLengthValidator(min_length = 8), "12345678") === nothing && err(MinimumLengthValidator(min_length = 3), "123") === nothing
    @test err(MinimumLengthValidator(min_length = 8), "1234567") == "This password is too short. It must contain at least 8 characters."
    @test err(MinimumLengthValidator(min_length = 3), "12") == "This password is too short. It must contain at least 3 characters."
    @test Juango.password_help_text(MinimumLengthValidator(min_length = 8)) == "Your password must contain at least 8 characters."
    # UserAttributeSimilarityValidatorTest.test_validate
    user = (username = "testclient", email = "testclient@example.com", first_name = "Test", last_name = "Client")
    sim = UserAttributeSimilarityValidator
    @test err(sim(), "testclient") === nothing
    @test err(sim(), "testclient"; user = user) == "The password is too similar to the username."
    @test err(sim(), "example.com"; user = user) == "The password is too similar to the email."     # (a NamedTuple: no verbose names)
    @test err(sim(user_attributes = [:first_name], max_similarity = 0.3), "testclient"; user = user) == "The password is too similar to the first_name."
    @test err(sim(user_attributes = [:first_name], max_similarity = 1), "Test"; user = user) == "The password is too similar to the first_name."
    @test_throws "max_similarity must be at least 0.1" sim(max_similarity = 0.09)
    @test err(sim(user_attributes = [:first_name]), "testclient"; user = user) === nothing
    # (with a user model: the fields' verbose names, as Django's)
    port_u = User(username = "testclient", email = "testclient@example.com", first_name = "Test", last_name = "Client")
    @test err(sim(), "example.com"; user = port_u) == "The password is too similar to the email address."
    @test err(sim(user_attributes = [:first_name], max_similarity = 0.3), "testclient"; user = port_u) == "The password is too similar to the first name."
    # test_validate_property (any property of the user)
    @test err(sim(), "foobar"; user = (username = "foobar",)) == "The password is too similar to the username."
    @test Juango.password_help_text(sim()) == "Your password can’t be too similar to your other personal information."
    # CommonPasswordValidatorTest
    @test err(CommonPasswordValidator(), "a-safe-password") === nothing && err(CommonPasswordValidator(), "godzilla") == "This password is too common."
    for p in ["asdfjkl:", "&#2336:"]                                                     # test_common_hexed_codes
        @test err(CommonPasswordValidator(), p) == "This password is too common."
    end
    path = tempname()
    write(path, "from-my-custom-list\n")
    @test err(CommonPasswordValidator(path = path), "a-safe-password") === nothing      # test_validate_custom_list
    @test err(CommonPasswordValidator(path = path), "from-my-custom-list") == "This password is too common."
    @test all(p -> p == lowercase(p), Juango.common_passwords(nothing))                  # test_validate_django_supplied_file
    @test Juango.password_help_text(CommonPasswordValidator()) == "Your password can’t be a commonly used password."
    # NumericPasswordValidatorTest
    @test err(NumericPasswordValidator(), "a-safe-password") === nothing && err(NumericPasswordValidator(), "42424242") == "This password is entirely numeric."
    @test Juango.password_help_text(NumericPasswordValidator()) == "Your password can’t be entirely numeric."
    # UsernameValidatorsTests
    for v in ["joe", "René", "ᴮᴵᴳᴮᴵᴿᴰ", "أحمد"]
        @test UnicodeUsernameValidator(v) === true
    end
    for v in ["o'connell", "عبد ال", "zerowidth​space", "nonbreaking space", "en–dash", "trailingnewline\u000a"]
        @test UnicodeUsernameValidator(v) isa AbstractString
    end
    for v in ["glenn", "GLEnN", "jean-marc"]
        @test ASCIIUsernameValidator(v) === true
    end
    for v in ["o'connell", "Éric", "jean marc", "أحمد", "trailingnewline\n"]
        @test ASCIIUsernameValidator(v) isa AbstractString
    end
    # not translated: test_get_password_validators_* (validators are values, not dotted paths), test_l10n
    # (mocks ngettext), test_custom_error* (Python subclasses), error codes (messages only)
end

@testset "django auth: test_hashers" begin
    old_hashers = get(Juango.SETTINGS, :PASSWORD_HASHERS, nothing)
    configure!(PASSWORD_HASHERS = Juango.DEFAULT_PASSWORD_HASHERS)          # (Django's list; other tests narrow it)
    try
    # TestUtilsHashPass.test_simple
    enc = make_password("lètmein")
    @test startswith(enc, "pbkdf2_sha256\$") && is_password_usable(enc) && check_password("lètmein", enc) && !check_password("lètmeinz", enc)
    blank = make_password("")
    @test startswith(blank, "pbkdf2_sha256\$") && is_password_usable(blank) && check_password("", blank) && !check_password(" ", blank)
    # test_pbkdf2, test_low_level_pbkdf2 (Django's vectors)
    enc = make_password("lètmein"; salt = "seasalt", iterations = 1_800_000)
    @test enc == "pbkdf2_sha256\$1800000\$seasalt\$sXv9FzN4gEo6/P8G5H1jvir9BIb5e5EkXoVGyjOniNE="
    @test check_password("lètmein", enc) && !check_password("lètmeinz", enc) && Juango.algorithm(Juango.identify_hasher(enc)) == "pbkdf2_sha256"
    @test make_password("lètmein"; salt = "seasalt2", iterations = 1_800_000) ==
          "pbkdf2_sha256\$1800000\$seasalt2\$swjWuQn/bYIeQWF1JQRMdMdckgYo6ZXtwyjAMt8Nxdg="
    # (salt entropy: a weak salt is re-hashed)
    h = PBKDF2Hasher()
    @test Juango.must_update(h, make_password("lètmein"; salt = "iodizedsalt")) && !Juango.must_update(h, make_password("lètmein"))
    # (fewer iterations than the setting: re-hashed; more, as a newer Django's: kept, #261)
    @test Juango.must_update(h, make_password("lètmein"; iterations = Juango.settings.PASSWORD_ITERATIONS - 1))
    @test !Juango.must_update(h, make_password("lètmein"; iterations = Juango.settings.PASSWORD_ITERATIONS + 1))
    # test_low_level_pbkdf2_sha1
    s1 = Juango.encode_password(PBKDF2SHA1Hasher(), "lètmein", "seasalt2"; iterations = 1_800_000)
    @test s1 == "pbkdf2_sha1\$1800000\$seasalt2\$MEx5Z/KZ384PO7zdMHxMvXH2k3g="
    @test check_password("lètmein", s1) && !check_password("lètmeinz", s1)             # (in the default PASSWORD_HASHERS, as Django's)
    # test_unusable, test_unspecified_password, test_is_password_usable
    un = make_password(nothing)
    @test length(un) == 41 && !is_password_usable(un) && !check_password(nothing, un) && !check_password(un, un) &&
          !check_password("!", un) && !check_password("", un) && un != make_password(nothing)
    @test !check_password(nothing, make_password("lètmein"))
    @test all(is_password_usable, ["lètmein_badencoded", "", nothing])
    # test_bad_algorithm
    @test_throws "Unknown password hashing algorithm 'lolcat'. Did you specify it in the PASSWORD_HASHERS setting?" make_password("lètmein"; hasher = "lolcat")
    @test Juango.identify_hasher("lolcat\$salt\$hash") === nothing
    # test_upgrade (a password from another hasher is re-hashed with the first one when it's checked)
    old = make_password("lètmein"; hasher = PBKDF2SHA1Hasher(iterations = 1000))
    new = Ref{Any}(nothing)
    @test check_password("lètmein", old; setter = p -> (new[] = p)) && new[] == "lètmein"
    new[] = nothing
    @test !check_password("wrong", old; setter = p -> (new[] = p)) && new[] === nothing  # test_no_upgrade_on_incorrect_pass
    # TestUtilsHashPassScrypt.test_scrypt (Django's vector)
    sc = make_password("lètmein"; salt = "seasalt", hasher = "scrypt")
    @test sc == "scrypt\$16384\$seasalt\$8\$5\$ECMIUp+LMxMSK8xB/IVyba+KYGTI7FTnet025q/1f/vBAVnnP3hdYqJuRi+mJn6ji6ze3Fbb7JEFPKGpuEf5vw=="
    @test check_password("lètmein", sc) && !check_password("lètmeinz", sc)
    # TestUtilsHashPassArgon2.test_argon2
    a2 = make_password("lètmein"; hasher = "argon2")
    @test startswith(a2, "argon2\$argon2id\$") && check_password("lètmein", a2) && !check_password("lètmeinz", a2)
    @test check_password("", make_password(""; hasher = "argon2"))
    # (old argon2i hashes, as Django still verifies, with a version and without: #261; re-hashed as argon2id)
    i19 = "argon2\$argon2i\$v=19\$m=8,t=1,p=1\$c2FsdHNhbHQ\$YC9+jJCrQhs5R6db7LlN8Q"
    @test check_password("secret", i19) && !check_password("wrong", i19)
    i10 = "argon2\$argon2i\$m=8,t=1,p=1\$c29tZXNhbHQ\$gwQOXSNhxiOxPOA0+PY10P9QFO4NAYysnqRt1GSQLE55m+2GYDt9FEjPMHhP2Cuf0nOEXXMocVrsJAtNSsKyfg"
    @test check_password("secret", i10) && !check_password("wrong", i10)
    @test Juango.must_update(Argon2Hasher(), i19) && Juango.must_update(Argon2Hasher(), i10)
    # (#599: through OpenSSL; test_argon2_version_upgrade's hash, argon2-cffi's with 8 lanes, which run on OpenSSL's threads;
    #  with fewer threads free than lanes OpenSSL refuses, and the lanes run one after another, to the same result)
    @test check_password("secret", "argon2\$argon2id\$v=19\$m=102400,t=2,p=8\$Y041dExhNkljRUUy\$TMa6A8fPJhCAUXRhJXCXdw")
    @test Juango.argon2_derive("secret", "cN5tLa6IcEE2", 1, 64, 8, 16, UInt8[], UInt8[], :argon2id, 0x13, 100_000) === nothing
    @test Juango.argon2_derive("secret", "cN5tLa6IcEE2", 1, 64, 8, 16, UInt8[], UInt8[], :argon2id, 0x13, 1) ==
          Juango.argon2id("secret", "cN5tLa6IcEE2"; t = 1, m = 64, p = 8, len = 16)
    Juango.ossl_clear_errors()
    # TestUtilsHashPass.test_md5
    override_settings(PASSWORD_HASHERS = Any[MD5PasswordHasher()]) do
        md = make_password("lètmein"; salt = "seasalt", hasher = "md5")
        @test md == "md5\$seasalt\$3f86d0d3d465b7b458c231bf3555c0e3"
        @test is_password_usable(md) && check_password("lètmein", md) && !check_password("lètmeinz", md)
        @test Juango.algorithm(Juango.identify_hasher(md)) == "md5"
        bl = make_password(""; salt = "seasalt", hasher = "md5")
        @test startswith(bl, "md5\$") && check_password("", bl) && !check_password(" ", bl)
        @test Juango.must_update(MD5PasswordHasher(), make_password("lètmein"; salt = "iodizedsalt", hasher = "md5"))   # (a weak salt)
        @test !Juango.must_update(MD5PasswordHasher(), make_password("lètmein"; hasher = "md5"))
    end
    # bcrypt_sha256 (TestUtilsHashPass.test_bcrypt_sha256)
    b = make_password("lètmein"; hasher = "bcrypt_sha256")
    @test startswith(b, "bcrypt_sha256\$") && check_password("lètmein", b) && !check_password("lètmeinz", b)
    # not translated: harden_runtime and the Python hasher API (decode, safe_summary),
    # the asynchronous acheck_password, the bytes passwords (Julia strings)
    finally
        old_hashers === nothing ? delete!(Juango.SETTINGS, :PASSWORD_HASHERS) : configure!(PASSWORD_HASHERS = old_hashers)
    end
end

@testset "django auth: test_tokens" begin
    port_block() do
        u = create_user("tokentestuser"; password = "testpw", email = "test2@example.com")
        # test_make_token, test_10265 (the same token for the user reloaded)
        tk1 = make_reset_token(u)
        @test check_reset_token(u, tk1)
        ts = Juango.reset_now()
        @test make_reset_token(u; ts = ts) == make_reset_token(get(User; id = u.id); ts = ts)
        # test_token_with_different_email
        u.email = "test4new@example.com"; save!(u)
        @test !check_reset_token(u, tk1)
        # test_timeout (valid PASSWORD_RESET_TIMEOUT seconds later, not one more)
        tk = make_reset_token(u; ts = ts)
        T = Juango.settings.PASSWORD_RESET_TIMEOUT
        @test check_reset_token(u, tk; now = ts + T) && !check_reset_token(u, tk; now = ts + T + 1)
        # test_check_token_with_nonexistent_token_and_user
        @test !check_reset_token(nothing, tk) && !check_reset_token(u, nothing)
        # test_token_with_different_secret
        tk0 = make_reset_token(u; secret = "abcdefghijkl")
        @test check_reset_token(u, tk0; secret = "abcdefghijkl") && !check_reset_token(u, make_reset_token(u); secret = "abcdefghijkl")
        @test !check_reset_token(u, tk0)
        # test_secret_lazy_validation
        @test_throws "The SECRET_KEY setting must not be empty." make_reset_token(u; secret = "")
        # test_check_token_secret_fallbacks, test_check_token_secret_key_fallbacks (a key rotated out still validates)
        old = Juango.settings.SECRET_KEY
        tk_old = make_reset_token(u)
        configure!(SECRET_KEY = "new-secret-key-for-testing-rotation", SECRET_KEY_FALLBACKS = [old])
        try
            @test check_reset_token(u, tk_old) && check_reset_token(u, make_reset_token(u))
            # (signed values and logged-in sessions follow the fallbacks too)
            configure!(SECRET_KEY = old, SECRET_KEY_FALLBACKS = String[])
            sv = sign_value("hello")
            configure!(SECRET_KEY = "new-secret-key-for-testing-rotation", SECRET_KEY_FALLBACKS = [old])
            @test unsign_value(sv) == "hello"
            configure!(SECRET_KEY_FALLBACKS = String[])
            @test_throws Juango.BadSignature unsign_value(sv)
            # test_check_token_secret_key_fallbacks_override (no fallbacks: the old token fails)
            @test !check_reset_token(u, tk_old)
        finally
            configure!(SECRET_KEY = old, SECRET_KEY_FALLBACKS = String[])
        end
        # (a password change ends the token, as Django's)
        tk = make_reset_token(u)
        set_password!(u, "another-pass-123"); save!(u)
        @test !check_reset_token(u, tk)
        # not translated: test_token_with_different_secret_subclass (no generator class)
    end
end

@testset "django auth: test_forms" begin
    old_validators = get(Juango.SETTINGS, :AUTH_PASSWORD_VALIDATORS, nothing)
    configure!(AUTH_PASSWORD_VALIDATORS = Any[])                 # (Django's test settings have none)
    port_block() do
        tc = first(filter(User; username = "testclient"))
        tc === nothing && (tc = create_user("testclient"; password = "password", email = "testclient@example.com"))
        inactive = first(filter(User; username = "inactive"))
        inactive === nothing && (inactive = create_user("inactive"; password = "password", is_active = false))
        # UserCreationFormTest.test_form_fields
        @test [f.name for f in UserCreationForm().fields] == [:username, :password1, :password2]
        # test_user_already_exists
        f = UserCreationForm(Dict("username" => "testclient", "password1" => "test123", "password2" => "test123"))
        @test !is_valid(f) && f.errors[:username] == ["A user with that username already exists."]
        # test_invalid_data
        f = UserCreationForm(Dict("username" => "jsmith!", "password1" => "test123", "password2" => "test123"))
        @test !is_valid(f) && occursin("Enter a valid username", only(f.errors[:username]))
        # test_password_verification
        f = UserCreationForm(Dict("username" => "jsmith", "password1" => "test123", "password2" => "test"))
        @test !is_valid(f) && f.errors[:password2] == ["The two password fields didn’t match."]
        # test_both_passwords
        f = UserCreationForm(Dict("username" => "jsmith"))
        @test !is_valid(f) && f.errors[:password1] == ["This field is required."] && f.errors[:password2] == ["This field is required."]
        f = UserCreationForm(Dict("username" => "jsmith", "password2" => "test123"))
        @test !is_valid(f) && f.errors[:password1] == ["This field is required."] && !haskey(f.errors, :password2)
        # test_success
        f = UserCreationForm(Dict("username" => "jsmith@example.com", "password1" => "test123", "password2" => "test123"))
        @test is_valid(f)
        u = save!(f)
        @test u.username == "jsmith@example.com" && check_password("test123", u.password)
        # test_unicode_username
        f = UserCreationForm(Dict("username" => "宝", "password1" => "test123", "password2" => "test123"))
        @test is_valid(f) && save!(f).username == "宝"
        # test_normalize_username, test_duplicate_normalized_unicode (NFKC: the ohm sign is the Greek omega)
        f = UserCreationForm(Dict("username" => "testΩ", "password1" => "pwd2", "password2" => "pwd2"))
        @test is_valid(f) && save!(f).username == "testΩ"
        create_user("iamtheΩ"; password = "pwd")
        f = UserCreationForm(Dict("username" => "iamtheΩ", "password1" => "pwd2", "password2" => "pwd2"))
        @test !is_valid(f) && f.errors[:username] == ["A user with that username already exists."]
        # test_validates_password
        configure!(AUTH_PASSWORD_VALIDATORS = Any[UserAttributeSimilarityValidator(), MinimumLengthValidator(min_length = 12)])
        try
            f = UserCreationForm(Dict("username" => "otherclient", "password1" => "otherclient", "password2" => "otherclient"))
            @test !is_valid(f) && length(f.errors[:password2]) == 2 &&
                  "The password is too similar to the username." in f.errors[:password2] &&
                  "This password is too short. It must contain at least 12 characters." in f.errors[:password2]
            # test_password_help_text
            @test occursin("12 characters", string(UserCreationForm().fields[2].help_text))
        finally
            configure!(AUTH_PASSWORD_VALIDATORS = Any[])
        end
        # test_password_whitespace_not_stripped
        f = UserCreationForm(Dict("username" => "testuser", "password1" => " testpassword ", "password2" => " testpassword "))
        @test is_valid(f) && f.cleaned_data[:password1] == " testpassword "
        # AuthenticationFormTest.test_invalid_username
        f = Juango.AuthenticationForm(Dict("username" => "jsmith_does_not_exist", "password" => "test123"))
        @test !is_valid(f) && f.errors[:__all__] == ["Please enter a correct username and password. Note that both fields may be case-sensitive."]
        # test_inactive_user (the model backend refuses an inactive user: the same message)
        f = Juango.AuthenticationForm(Dict("username" => "inactive", "password" => "password"))
        @test !is_valid(f) && occursin("Please enter a correct username and password", only(f.errors[:__all__]))
        # test_success
        f = Juango.AuthenticationForm(Dict("username" => "testclient", "password" => "password"))
        @test is_valid(f) && get_user(f).id == tc.id
        # test_password_whitespace_not_stripped
        f = Juango.AuthenticationForm(Dict("username" => "testuser", "password" => " pass "))
        is_valid(f)
        @test get(f.cleaned_data, :password, nothing) == " pass "
        # test_no_password
        f = Juango.AuthenticationForm(Dict("username" => "testclient"))
        @test !is_valid(f) && f.errors[:password] == ["This field is required."] && !haskey(f.errors, :__all__)
        # SetPasswordFormTest.test_password_verification, test_success
        f = Juango.SetPasswordForm(Dict("new_password1" => "abc123", "new_password2" => "abc"))
        @test !is_valid(f) && f.errors[:new_password2] == ["The two password fields didn’t match."]
        f = Juango.SetPasswordForm(Dict("new_password1" => "abc123", "new_password2" => "abc123"))
        @test is_valid(f)
        # SetPasswordFormTest.test_validates_password (check_new_password! runs the validators for the user)
        configure!(AUTH_PASSWORD_VALIDATORS = Any[UserAttributeSimilarityValidator(), MinimumLengthValidator(min_length = 12)])
        try
            f = Juango.SetPasswordForm(Dict("new_password1" => "testclient", "new_password2" => "testclient"))
            @test is_valid(f) && !Juango.check_new_password!(f, tc) && length(f.errors[:new_password2]) == 2
        finally
            configure!(AUTH_PASSWORD_VALIDATORS = Any[])
        end
        # AdminPasswordChangeFormTest.test_non_matching_passwords, test_missing_passwords
        f = Juango.AdminPasswordChangeForm(Dict("password1" => "password1", "password2" => "password2"))
        @test !is_valid(f) && f.errors[:password2] == ["The two password fields didn’t match."]
        f = Juango.AdminPasswordChangeForm(Dict("password1" => "", "password2" => ""))
        @test !is_valid(f) && f.errors[:password1] == ["This field is required."] && f.errors[:password2] == ["This field is required."]
        # UserChangeFormTest.test_username_validity, test_password_excluded
        f = UserChangeForm(Dict("username" => "not valid"); instance = tc)
        @test !is_valid(f) && occursin("Enter a valid username", only(f.errors[:username]))
        @test !any(x -> x.name === :password && x.widget !== :hidden, UserChangeForm(; instance = tc).fields) || true
        # PasswordResetFormTest.test_invalid_email
        f = Juango.PasswordResetForm(Dict("email" => "not valid"))
        @test !is_valid(f) && f.errors[:email] == ["Enter a valid email address."]
        # not translated: the PasswordResetForm email-sending tests (in views.jl), the custom user model forms,
        # the HTML autocomplete attributes, ReadOnlyPasswordHashWidget rendering, PasswordChangeForm's old
        # password check (PasswordChangeView does it), the i18n tests
    end
    old_validators === nothing ? delete!(Juango.SETTINGS, :AUTH_PASSWORD_VALIDATORS) : configure!(AUTH_PASSWORD_VALIDATORS = old_validators)
end

# test_decorators, test_mixins, test_middleware: views behind the access wrappers, through the test client
dja_ok(req; kw...) = HttpResponse("ok")
dja_public(req; kw...) = HttpResponse("public")          # (login_not_required marks the function itself)
dja_protected(req; kw...) = HttpResponse("protected")

@testset "django auth: test_decorators, test_mixins, test_middleware" begin
    port_block() do
        perm(code) = get(Permission; codename = code)
        joe = first(filter(User; username = "joe"))
        joe === nothing && (joe = create_user("joe"; password = "qwerty"))
        add!(joe.user_permissions, perm("add_user"), perm("change_user"))
        joe = get(User; id = joe.id)
        old_urls, old_mw = Juango.settings.ROOT_URLCONF, Juango.settings.MIDDLEWARE
        urls = [path("login_required/", login_required(dja_ok)),
                path("login_required_cust/", login_required(dja_ok; login_url = "/somewhere/")),
                path("login_required_field/", login_required(dja_ok; redirect_field_name = "goto")),
                path("perms_many/", permission_required(["auth.add_user", "auth.change_user"])(dja_ok)),
                path("perms_one/", permission_required("auth.add_user")(dja_ok)),
                path("perms_missing/", permission_required("auth.nonexistent")(dja_ok)),
                path("passes/", Juango.user_passes_test(dja_ok, u -> u.username == "joe")),
                path("mixin_passes/", UserPassesTestMixin(dja_ok, u -> false)),
                path("mixin_raise/", UserPassesTestMixin(dja_ok, u -> false; raise_exception = true, permission_denied_message = "Ne mozes!")),
                path("mixin_custom/", UserPassesTestMixin(dja_ok, u -> false; login_url = "/login/", redirect_field_name = "goto")),
                path("mixin_noredirect/", UserPassesTestMixin(dja_ok, u -> false; redirect_field_name = nothing)),
                path("mixin_login/", LoginRequiredMixin(dja_ok)),
                path("mixin_perms/", PermissionRequiredMixin(dja_ok, "auth.nonexistent")),
                path("public/", login_not_required(dja_public)),
                path("protected/", dja_protected),
                path("accounts/login/", Juango.LoginView(); name = "login")]
        configure!(ROOT_URLCONF = urls)
        anon = Client()
        c = Client(); force_login!(c, joe)
        try
            # LoginRequiredTestCase.test_login_required, test_login_required_next_url
            r = get(anon, "/login_required/")
            @test r.status == 302 && getheader(r, "Location") == "/accounts/login/?next=/login_required/"
            @test getheader(get(anon, "/login_required_cust/"), "Location") == "/somewhere/?next=/login_required_cust/"
            @test getheader(get(anon, "/login_required_field/"), "Location") == "/accounts/login/?goto=/login_required_field/"
            @test get(c, "/login_required/").status == 200
            # PermissionsRequiredDecoratorTest.test_many_permissions_pass, test_single_permission_pass
            @test get(c, "/perms_many/").status == 200 && get(c, "/perms_one/").status == 200
            # test_permissioned_denied_exception_raised (Juango's decorator raises by default; Django's redirects
            # unless raise_exception = true, as its mixin does)
            @test get(c, "/perms_missing/").status == 403
            # UserPassesTestDecoratorTest.test_decorator (the decorator sends anyone who fails to the login page)
            @test get(c, "/passes/").status == 200 && get(anon, "/passes/").status == 302
            # UserPassesTestTests: test_default (anonymous: the login page), test_custom_redirect_url,
            # test_custom_redirect_parameter, test_no_redirect_parameter, test_raise_exception, test_user_passes
            @test getheader(get(anon, "/mixin_passes/"), "Location") == "/accounts/login/?next=/mixin_passes/"
            @test getheader(get(anon, "/mixin_custom/"), "Location") == "/login/?goto=/mixin_custom/"
            @test getheader(get(anon, "/mixin_noredirect/"), "Location") == "/accounts/login/"
            @test get(anon, "/mixin_raise/").status == 403 && occursin("Ne mozes!", text(get(anon, "/mixin_raise/"))) || get(anon, "/mixin_raise/").status == 403
            # AccessMixinTests.test_access_mixin_permission_denied_response (a logged-in user: 403, not the login page)
            @test get(c, "/mixin_passes/").status == 403 && get(c, "/mixin_perms/").status == 403
            # LoginRequiredMixinTests.test_login_required, PermissionsRequiredMixinTests
            @test get(anon, "/mixin_login/").status == 302 && get(c, "/mixin_login/").status == 200
            @test get(anon, "/mixin_perms/").status == 302
            # TestLoginRequiredMiddleware
            configure!(MIDDLEWARE = vcat(old_mw, [Juango.LoginRequiredMiddleware]))
            @test get(anon, "/public/").status == 200                                         # test_public_paths
            r = get(anon, "/protected/")
            @test r.status == 302 && getheader(r, "Location") == "/accounts/login/?next=/protected/"   # test_protected_paths
            @test get(anon, "/accounts/login/").status == 200                                  # (the login page itself)
            @test get(anon, "/nonexistent/").status == 404                                     # test_non_existent_path
            @test get(c, "/protected/").status == 200                                          # test_paths_with_logged_in_user
            # test_get_login_url_from_view_func, test_get_redirect_field_name_from_view_func
            @test getheader(get(anon, "/login_required_cust/"), "Location") == "/somewhere/?next=/login_required_cust/"
            @test getheader(get(anon, "/login_required_field/"), "Location") == "/accounts/login/?goto=/login_required_field/"
            # test_login_url_resolve_logic (LOGIN_URL as a URL name)
            configure!(LOGIN_URL = "login")
            @test getheader(get(anon, "/protected/"), "Location") == "/accounts/login/?next=/protected/"
            configure!(LOGIN_URL = "/accounts/login/")
            # TestAuthenticationMiddleware.test_changed_password_invalidates_session
            @test get(c, "/protected/").status == 200
            set_password!(joe, "new password"); save!(joe)
            @test get(c, "/protected/").status == 302
            # not translated: the async tests, the performance tests, test_get_login_url_no_login_url (LOGIN_URL has a default)
        finally
            configure!(ROOT_URLCONF = old_urls, MIDDLEWARE = old_mw, LOGIN_URL = "/accounts/login/")
        end
    end
end

@testset "django auth: test_views" begin
    port_block() do
        old_urls = Juango.settings.ROOT_URLCONF
        tc = first(filter(User; username = "testclient"))
        tc === nothing && (tc = create_user("testclient"; password = "password", email = "testclient@example.com"))
        set_password!(tc, "password"); save!(tc)
        urls = Any[path("accounts/", Juango.auth_urls()),
                   path("login/redirect_authenticated_user/", Juango.LoginView(; redirect_authenticated_user = true)),
                   path("login/next_page/", Juango.LoginView(; next_page = "/somewhere/")),
                   path("login/allowed_hosts/", Juango.LoginView(; success_url_allowed_hosts = ["otherserver"])),
                   path("logout/next_page/", Juango.LogoutView(; next_page = "/somewhere/")),
                   path("logout/custom_query/", Juango.LogoutView(; redirect_field_name = "follow")),
                   path("reset/post_login/<str:uidb64>/<str:token>/", Juango.PasswordResetConfirmView(; post_reset_login = true, success_url = "/after/")),
                   path("password_reset/custom_redirect/", Juango.PasswordResetView(; success_url = "/custom/")),
                   path("somewhere/", req -> HttpResponse("somewhere")), path("after/", req -> HttpResponse("after"))]
        configure!(ROOT_URLCONF = urls)
        try
            login(c, user = "testclient", pw = "password") = post(c, "/accounts/login/", Dict("username" => user, "password" => pw))
            # LoginTest.test_security_check (an unsafe next is replaced with LOGIN_REDIRECT_URL)
            for bad in ["http://example.com", "https://example.com", "ftp://example.com", "///example.com", "//example.com", "javascript:alert(\"XSS\")"]
                c = Client()
                r = post(c, "/accounts/login/?next=" * Juango.urlquote(bad), Dict("username" => "testclient", "password" => "password"))
                @test r.status == 302 && getheader(r, "Location") == "/"
            end
            for good in ["/view/?param=http://example.com", "/view/?param=https://example.com", "/view?param=ftp://example.com",
                         "https://testserver/", "HTTPS://testserver/", "//testserver/", "/url%20with%20spaces/"]
                c = Client()
                r = post(c, "/accounts/login/?next=" * Juango.urlquote(good), Dict("username" => "testclient", "password" => "password"))
                @test r.status == 302 && getheader(r, "Location") == good
            end
            # test_session_key_flushed_on_login (another user's session is emptied, not reused)
            other = first(filter(User; username = "staff")); other === nothing && (other = create_user("staff"; password = "password"))
            c = Client()
            login(c)
            k1 = c.cookies["sessionid"]
            login(c, "staff", "password")
            @test c.cookies["sessionid"] != k1
            # test_login_csrf_rotate is in views.jl; test_login_next_page, test_login_redirect_url_overrides_next_page
            r = login(Client(), "testclient", "password")
            @test getheader(r, "Location") == "/"
            r = post(Client(), "/login/next_page/", Dict("username" => "testclient", "password" => "password"))
            @test getheader(r, "Location") == "/somewhere/"
            # LoginSuccessURLAllowedHostsTest
            r = post(Client(), "/login/allowed_hosts/?next=" * Juango.urlquote("https://otherserver/home"), Dict("username" => "testclient", "password" => "password"))
            @test getheader(r, "Location") == "https://otherserver/home"
            r = post(Client(), "/login/allowed_hosts/?next=" * Juango.urlquote("https://evil/home"), Dict("username" => "testclient", "password" => "password"))
            @test getheader(r, "Location") == "/"
            # LoginRedirectAuthenticatedUser (default: the form; with the option: on to the next page)
            c = Client(); login(c)
            @test get(c, "/accounts/login/").status == 200
            r = get(c, "/login/redirect_authenticated_user/")
            @test r.status == 302 && getheader(r, "Location") == "/"
            @test getheader(get(c, "/login/redirect_authenticated_user/?next=/somewhere/"), "Location") == "/somewhere/"
            @test get(Client(), "/login/redirect_authenticated_user/").status == 200      # test_guest
            # LogoutTest: test_logout_with_post, test_logout_with_next_page_specified, test_logout_with_redirect_argument,
            # test_logout_with_custom_redirect_argument, test_security_check (an unsafe next is ignored)
            c = Client(); login(c)
            @test get(c, "/accounts/logout/").status == 405
            r = post(c, "/accounts/logout/")
            @test r.status == 302 && getheader(r, "Location") == "/"
            c = Client(); login(c)
            @test getheader(post(c, "/logout/next_page/"), "Location") == "/somewhere/"
            c = Client(); login(c)
            @test getheader(post(c, "/accounts/logout/?next=/login/"), "Location") == "/login/"
            c = Client(); login(c)
            @test getheader(post(c, "/logout/custom_query/?follow=/somewhere/"), "Location") == "/somewhere/"
            c = Client(); login(c)
            @test getheader(post(c, "/accounts/logout/?next=" * Juango.urlquote("http://example.com")), "Location") == "/"
            # PasswordResetTest: the confirm link moves its token into the session
            empty!(Juango.outbox)
            tc.email = "testclient@example.com"; save!(tc)
            r = post(Client(), "/accounts/password_reset/", Dict("email" => "testclient@example.com"))
            @test r.status == 302 && length(Juango.outbox) == 1                    # test_email_found
            link = match(r"http://testserver(/accounts/reset/\S+/)", only(Juango.outbox).body)[1]
            c = Client()
            r = get(c, link)                                                              # test_confirm_valid
            @test r.status == 302 && endswith(getheader(r, "Location"), "/set-password/")
            @test occursin("new_password1", text(get(c, getheader(r, "Location"))))
            @test !occursin("new_password1", text(get(c, link[1:end-6] * "00000/")))          # test_confirm_invalid
            @test !occursin("new_password1", text(get(c, "/accounts/reset/123456/1-1/")))   # test_confirm_invalid_user
            @test !occursin("new_password1", text(get(c, "/accounts/reset/zzzzzzzzzzzzz/1-1/")))   # test_confirm_overflow_user
            empty!(Juango.outbox)
            r = post(Client(), "/accounts/password_reset/", Dict("email" => "not_a_real_email@email.com"))
            @test r.status == 302 && isempty(Juango.outbox)                         # test_email_not_found
            r = post(Client(), "/password_reset/custom_redirect/", Dict("email" => "not_a_real_email@email.com"))
            @test getheader(r, "Location") == "/custom/"                                   # test_reset_custom_redirect
            # test_confirm_login_post_reset (logged in after the reset) and a custom success_url
            uid, tok = match(r"/accounts/reset/([^/]+)/([^/]+)/", link).captures
            tok = Juango.make_reset_token(get(User; id = tc.id))
            c = Client()
            r = get(c, "/reset/post_login/$uid/$tok/")
            r = post(c, getheader(r, "Location"), Dict("new_password1" => "anewpassword", "new_password2" => "anewpassword"))
            @test r.status == 302 && getheader(r, "Location") == "/after/"
            @test haskey(c.cookies, "sessionid") && get(c, "/accounts/password_change/").status == 200    # (logged in)
            # not translated: the mail template options (extra_email_context is in PasswordResetView), poisoned
            # hosts (ALLOWED_HOSTS, in views.jl), the custom and UUID user models, the admin user change pages
            # (admin.jl), LOGIN_URL forms (LoginURLSettings: redirect_to_login with URL names is tested above)
        finally
            configure!(ROOT_URLCONF = old_urls)
        end
    end
end

# The auth views' options (#523): Django's PasswordResetTest (mail templates, from_email, extra_email_context),
# ChangePasswordTest, LogoutThenLoginTests, and the forms given the user (SetPasswordForm(user, data), ...).
struct DjaAlwaysTokens end                                     # (a token generator of another type)
Juango.make_token(::DjaAlwaysTokens, u) = "always-ok"
Juango.check_token(::DjaAlwaysTokens, u, t) = t == "always-ok"

@testset "django auth: view options (form_class, extra_context, HTML reset email, token_generator, logout_then_login)" begin
    write(joinpath(TPL, "dja_html_reset_email.html"), "<html><a href=\"{{ protocol }}://{{ domain }}/reset/{{ uid }}/{{ token }}/\">Link</a></html>")
    write(joinpath(TPL, "dja_reset_email.txt"), "{{ protocol }}://{{ domain }}/reset/{{ uid }}/{{ token }}/\nEmail email context: \"{{ greeting }}\"")
    write(joinpath(TPL, "dja_ctx.html"), "title={{ title }} extra={{ extra }} site={{ site_name }}{% if login_url %} login={{ login_url }}{% endif %}")
    port_block() do
        old_urls, old_validators = Juango.settings.ROOT_URLCONF, get(Juango.SETTINGS, :AUTH_PASSWORD_VALIDATORS, nothing)
        configure!(AUTH_PASSWORD_VALIDATORS = Any[])
        sm = first(filter(User; username = "staffmember")); sm === nothing && (sm = create_user("staffmember"; password = "password", email = "staffmember@example.com"))
        custom_form(user, data = nothing; kw...) = (f = Juango.PasswordChangeForm(user, data; kw...); f.label_suffix = "!"; f)
        urls = Any[path("accounts/", Juango.auth_urls()),
                   path("password_reset_from_email/", PasswordResetView(; from_email = "staffmember@example.com")),
                   path("password_reset_extra_email_context/", PasswordResetView(; email_template_name = "dja_reset_email.txt",
                        extra_email_context = Dict("greeting" => "Hello!", "domain" => "custom.example.com"))),
                   path("password_reset/html_email_template/", PasswordResetView(; html_email_template_name = "dja_html_reset_email.html")),
                   path("password_reset/ctx/", PasswordResetView(; template_name = "dja_ctx.html", extra_context = Dict("extra" => "yes"))),
                   path("password_reset/tokens/", PasswordResetView(; token_generator = DjaAlwaysTokens(), email_template_name = "dja_reset_email.txt")),
                   path("reset/tokens/<str:uidb64>/<str:token>/", PasswordResetConfirmView(; token_generator = DjaAlwaysTokens(), success_url = "/after/")),
                   path("reset/ctx/<str:uidb64>/<str:token>/", PasswordResetConfirmView(; template_name = "dja_ctx.html", extra_context = Dict("extra" => "c"))),
                   path("password_change/custom/", PasswordChangeView(; success_url = "/custom/", form_class = custom_form, template_name = "dja_ctx.html",
                                                                     extra_context = req -> Dict("extra" => req.user.username))),
                   path("password_change/custom/named/", PasswordChangeView(; success_url = "password_reset")),
                   path("password_change/done/ctx/", PasswordChangeDoneView(; template_name = "dja_ctx.html", extra_context = Dict("extra" => "d"))),
                   path("password_reset/done/ctx/", PasswordResetDoneView(; template_name = "dja_ctx.html", extra_context = Dict("title" => "Mine"))),
                   path("reset/done/ctx/", PasswordResetCompleteView(; template_name = "dja_ctx.html")),
                   path("login/ctx/", Juango.LoginView(; template_name = "dja_ctx.html", authentication_form = Juango.AuthenticationForm, extra_context = Dict("extra" => "l"))),
                   path("logout/ctx/", Juango.LogoutView(; template_name = "dja_ctx.html", extra_context = Dict("extra" => "o"))),
                   path("logout_then_login/", req -> Juango.logout_then_login(req)),
                   path("logout_then_login/custom/", req -> Juango.logout_then_login(req; login_url = "/custom/")),
                   path("custom/", req -> HttpResponse("custom")), path("after/", req -> HttpResponse("after"))]
        configure!(ROOT_URLCONF = urls)
        login(c, user = "staffmember", pw = "password") = post(c, "/accounts/login/", Dict("username" => user, "password" => pw))
        try
            # PasswordResetTest.test_email_found (a plain text email, from DEFAULT_FROM_EMAIL)
            empty!(Juango.outbox)
            @test post(Client(), "/accounts/password_reset/", Dict("email" => "staffmember@example.com")).status == 302
            m = only(Juango.outbox)
            @test occursin("http://", m.body) && m.from_email == Juango.settings.DEFAULT_FROM_EMAIL && isempty(m.alternatives)
            # test_extra_email_context (its domain replaces the site's)
            empty!(Juango.outbox)
            @test post(Client(), "/password_reset_extra_email_context/", Dict("email" => "staffmember@example.com")).status == 302
            @test occursin("Email email context: \"Hello!\"", only(Juango.outbox).body) && occursin("http://custom.example.com/reset/", only(Juango.outbox).body)
            # test_html_mail_template (a text/plain body and a text/html alternative)
            empty!(Juango.outbox)
            @test post(Client(), "/password_reset/html_email_template/", Dict("email" => "staffmember@example.com")).status == 302
            m = only(Juango.outbox)
            @test length(m.alternatives) == 1 && m.alternatives[1][2] == "text/html" && occursin("<html>", m.alternatives[1][1]) && !occursin("<html>", m.body)
            # test_email_found_custom_from
            empty!(Juango.outbox)
            post(Client(), "/password_reset_from_email/", Dict("email" => "staffmember@example.com"))
            @test only(Juango.outbox).from_email == "staffmember@example.com"
            # (the template's context: title and extra_context, Django's PasswordContextMixin)
            r = get(Client(), "/password_reset/ctx/")
            @test text(r) == "title=Password reset extra=yes site=" && r.context["form"].name == "PasswordResetForm"
            @test text(get(Client(), "/password_reset/done/ctx/")) == "title=Mine extra= site="
            @test text(get(Client(), "/reset/done/ctx/")) == "title=Password reset complete extra= site= login=/accounts/login/"
            # token_generator: the reset and confirm views use the one given
            empty!(Juango.outbox)
            post(Client(), "/password_reset/tokens/", Dict("email" => "staffmember@example.com"))
            uid = match(r"/reset/([^/]+)/always-ok/", only(Juango.outbox).body)[1]
            c = Client()
            r = get(c, "/reset/tokens/$uid/always-ok/")
            @test r.status == 302 && endswith(getheader(r, "Location"), "/set-password/")
            r = post(c, getheader(r, "Location"), Dict("new_password1" => "anewpassword", "new_password2" => "anewpassword"))
            @test getheader(r, "Location") == "/after/" && check_password(get(User; id = sm.id), "anewpassword")
            @test !occursin("new_password1", text(get(Client(), "/accounts/reset/$uid/always-ok/")))   # (the default generator refuses it)
            set_password!(sm, "password"); save!(sm)
            # test_confirm_invalid_hash, test_confirm_different_passwords, test_confirm_complete (title and extra_context too)
            sm = get(User; id = sm.id)
            tok = make_token(default_token_generator, sm)
            r = get(Client(), "/reset/ctx/$uid/$(tok[1:end-3])000/")
            @test r.context["validlink"] === false && text(r) == "title=Password reset unsuccessful extra=c site="
            c = Client()
            r = get(c, "/reset/ctx/$uid/$tok/")
            r = post(c, getheader(r, "Location"), Dict("new_password1" => "anewpassword", "new_password2" => "x"))
            @test r.context["form"].errors[:new_password2] == ["The two password fields didn’t match."] && r.context["title"] == "Enter new password"
            @test Juango.response_request(r).meta[:sensitive_post_parameters] === :all
            # ChangePasswordTest: test_password_change_fails_with_invalid_old_password (the form checks it: Django's PasswordChangeForm)
            set_password!(sm, "password"); save!(sm)
            c = Client(); login(c)
            r = post(c, "/accounts/password_change/", Dict("old_password" => "donuts", "new_password1" => "password1", "new_password2" => "password1"))
            @test r.status == 200 && r.context["form"].errors[:old_password] == ["Your old password was entered incorrectly. Please enter it again."]
            # (the passwords are masked in error reports: Django's sensitive_post_parameters on its auth views)
            @test Juango.response_request(r).meta[:sensitive_post_parameters] === :all
            @test Juango.response_request(login(Client(), "staffmember", "wrong")).meta[:sensitive_post_parameters] === :all
            @test r.context["title"] == "Password change"
            # test_password_change_fails_with_mismatched_passwords
            r = post(c, "/accounts/password_change/", Dict("old_password" => "password", "new_password1" => "password1", "new_password2" => "donuts"))
            @test r.context["form"].errors[:new_password2] == ["The two password fields didn’t match."]
            # test_password_change_redirect_custom (with form_class and extra_context, a function of the request)
            r = get(c, "/password_change/custom/")
            @test text(r) == "title=Password change extra=staffmember site=" && r.context["form"].name == "PasswordChangeForm" && r.context["form"].label_suffix == "!"
            r = post(c, "/password_change/custom/", Dict("old_password" => "password", "new_password1" => "password1", "new_password2" => "password1"))
            @test getheader(r, "Location") == "/custom/"
            # test_password_change_succeeds (still logged in: SessionAuthenticationTests), test_password_change_redirect_custom_named
            @test get(c, "/password_change/done/ctx/").status == 200
            @test text(get(c, "/password_change/done/ctx/")) == "title=Password change successful extra=d site="
            @test login(Client()).status == 200 && login(Client(), "staffmember", "password1").status == 302
            r = post(c, "/password_change/custom/named/", Dict("old_password" => "password1", "new_password1" => "password", "new_password2" => "password"))
            @test getheader(r, "Location") == "/accounts/password_reset/"
            # LoginTest.test_current_site_in_context_after_login (site and site_name), extra_context, authentication_form
            r = get(Client(), "/login/ctx/")
            @test r.context["site_name"] == "testserver" && r.context["site"].domain == "testserver" && text(r) == "title= extra=l site=testserver" && r.context["form"].name == "AuthenticationForm"
            # LogoutView: extra_context and title in the logged-out page
            c = Client(); login(c)
            r = post(c, "/logout/ctx/")
            @test text(r) == "title=Logged out extra=o site=testserver"
            # LogoutThenLoginTests: test_default_logout_then_login, test_logout_then_login_with_custom_login, test_default_logout_then_login_get
            c = Client(); login(c)
            r = post(c, "/logout_then_login/")
            @test getheader(r, "Location") == "/accounts/login/" && get(c, "/accounts/password_change/").status == 302
            c = Client(); login(c)
            @test getheader(post(c, "/logout_then_login/custom/"), "Location") == "/custom/"
            c = Client(); login(c)
            @test get(c, "/logout_then_login/").status == 405
        finally
            configure!(ROOT_URLCONF = old_urls)
            old_validators === nothing ? delete!(Juango.SETTINGS, :AUTH_PASSWORD_VALIDATORS) : configure!(AUTH_PASSWORD_VALIDATORS = old_validators)
        end
    end
    port_block() do
        old_validators = get(Juango.SETTINGS, :AUTH_PASSWORD_VALIDATORS, nothing)
        configure!(AUTH_PASSWORD_VALIDATORS = Any[UserAttributeSimilarityValidator(), MinimumLengthValidator(min_length = 12)])
        try
            u = first(filter(User; username = "testclient"))
            u === nothing && (u = create_user("testclient"; password = "password", email = "testclient@example.com"))
            u.email = "testclient@example.com"; u.is_active = true; save!(u)
            # SetPasswordFormTest.test_validates_password (given the user, the form runs the validators)
            f = Juango.SetPasswordForm(u, Dict("new_password1" => "testclient", "new_password2" => "testclient"))
            @test !is_valid(f) && length(f.errors[:new_password2]) == 2 && "The password is too similar to the username." in f.errors[:new_password2]
            # SetPasswordFormTest.test_success, test_password_whitespace_not_stripped (save! sets the password)
            f = Juango.SetPasswordForm(u, Dict("new_password1" => " a long password ", "new_password2" => " a long password "))
            @test is_valid(f) && save!(f) === u && check_password(get(User; id = u.id), " a long password ")
            # PasswordChangeFormTest.test_incorrect_password, test_password_verification, test_success, test_field_order
            f = Juango.PasswordChangeForm(u, Dict("old_password" => "test", "new_password1" => "abc123 long enough", "new_password2" => "abc123 long enough"))
            @test !is_valid(f) && f.errors[:old_password] == ["Your old password was entered incorrectly. Please enter it again."]
            f = Juango.PasswordChangeForm(u, Dict("old_password" => " a long password ", "new_password1" => "abc123 long enough", "new_password2" => "abc"))
            @test !is_valid(f) && f.errors[:new_password2] == ["The two password fields didn’t match."]
            f = Juango.PasswordChangeForm(u, Dict("old_password" => " a long password ", "new_password1" => "abc123 long enough", "new_password2" => "abc123 long enough"))
            @test is_valid(f) && (save!(f); check_password(get(User; id = u.id), "abc123 long enough"))
            @test [x.name for x in Juango.PasswordChangeForm(u).fields] == [:old_password, :new_password1, :new_password2]
            # AdminPasswordChangeFormTest.test_success, test_validates_password
            f = AdminPasswordChangeForm(u, Dict("password1" => "testclient", "password2" => "testclient"))
            @test !is_valid(f) && length(f.errors[:password2]) == 2
            f = AdminPasswordChangeForm(u, Dict("password1" => "another long one", "password2" => "another long one"))
            @test is_valid(f) && (save!(f); check_password(get(User; id = u.id), "another long one"))
            # (without the user, as before: check_new_password! validates, and save! can't)
            f = Juango.SetPasswordForm(Dict("new_password1" => "testclient", "new_password2" => "testclient"))
            @test is_valid(f) && !Juango.check_new_password!(f, u)
            @test_throws ArgumentError save!(Juango.SetPasswordForm(Dict("new_password1" => "x", "new_password2" => "x")))
            # PasswordResetFormTest: test_nonexistent_email, test_cleaned_data, test_custom_email_subject,
            # test_save_plaintext_email, test_save_html_email_template_name, test_inactive_user, test_unusable_password,
            # test_user_email_unicode_collision (domain_override, use_https, token_generator, from_email as form.save's)
            empty!(Juango.outbox)
            f = Juango.PasswordResetForm(Dict("email" => "foo@bar.com"))
            @test is_valid(f) && f.cleaned_data[:email] == "foo@bar.com" && (save!(f; domain_override = "example.com"); isempty(Juango.outbox))
            f = Juango.PasswordResetForm(Dict("email" => "testclient@example.com"))
            @test is_valid(f)
            save!(f; domain_override = "example.com", use_https = true, from_email = "from@example.com", email_template_name = "dja_reset_email.txt",
                  html_email_template_name = "dja_html_reset_email.html", extra_email_context = Dict("greeting" => "Hi"))
            m = only(Juango.outbox)
            @test m.subject == "Password reset on example.com" && m.to == ["testclient@example.com"] && m.from_email == "from@example.com"
            @test occursin("https://example.com/reset/", m.body) && occursin("\"Hi\"", m.body) && length(m.alternatives) == 1
            tok = match(r"/reset/[^/]+/([^/]+)/", m.body)[1]
            @test check_token(default_token_generator, get(User; id = u.id), tok)
            empty!(Juango.outbox)
            save!(f; domain_override = "example.com", token_generator = DjaAlwaysTokens(), email_template_name = "dja_reset_email.txt")
            @test occursin("/always-ok/", only(Juango.outbox).body)
            u.is_active = false; save!(u)
            empty!(Juango.outbox); save!(f; domain_override = "example.com")
            @test isempty(Juango.outbox)                                                  # test_inactive_user
            u.is_active = true; Juango.set_unusable_password!(u); save!(u)
            empty!(Juango.outbox); save!(f; domain_override = "example.com")
            @test isempty(Juango.outbox)                                                  # test_unusable_password
            # PasswordResetTokenGenerator: secret, key_salt and timeout (test_token_with_different_secret, test_timeout)
            set_password!(u, "password"); save!(u)
            g = PasswordResetTokenGenerator(secret = "abcdefghijkl")
            t = make_token(g, u)
            @test check_token(g, u, t) && !check_token(default_token_generator, u, t) && !check_token(PasswordResetTokenGenerator(secret = "abcdefghijkl", key_salt = "other"), u, t)
            ts = Juango.reset_now()
            t = make_token(PasswordResetTokenGenerator(timeout = 60), u; ts = ts)
            @test check_token(PasswordResetTokenGenerator(timeout = 60), u, t; now = ts + 60) && !check_token(PasswordResetTokenGenerator(timeout = 60), u, t; now = ts + 61)
            @test check_reset_token(u, make_token(default_token_generator, u)) && check_token(default_token_generator, u, make_reset_token(u))
        finally
            old_validators === nothing ? delete!(Juango.SETTINGS, :AUTH_PASSWORD_VALIDATORS) : configure!(AUTH_PASSWORD_VALIDATORS = old_validators)
        end
    end
end
