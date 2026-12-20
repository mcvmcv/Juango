# Django's mail tests, ported (#227): tests/mail (MailTests, the backend tests for locmem, console,
# file and dummy).
# julia --project=test test/django_mail.jl   (see setup.jl)
#
# Juango's message is rendered by message_string (Django's message() returns an email.message
# object): the tests read its headers back. Juango encodes header text as base64 (Django: quoted-
# printable or base64), and its body parts are always base64. Each test keeps its Django name in a comment.
@isdefined(TEST_SETUP_DONE) || include("setup.jl")

"The headers of a rendered message, in order, as name => value pairs."
function dml_headers(m::EmailMessage)
    s = Juango.message_string(m)
    head = s[1:first(findfirst("\r\n\r\n", s)) - 1]
    [String(strip(k)) => String(strip(v)) for (k, v) in (split(l, ':'; limit = 2) for l in split(head, "\r\n") if occursin(':', l))]
end
dml_get(hs, name) = (i = findfirst(p -> lowercase(p.first) == lowercase(name), hs); i === nothing ? nothing : hs[i].second)
dml_count(hs, name) = count(p -> lowercase(p.first) == lowercase(name), hs)
dml_b64(s) = "=?utf-8?b?" * Juango.base64encode(s) * "?="

@testset "django mail: MailTests" begin
    m = EmailMessage("Subject", "Content"; from_email = "from@example.com", to = ["to@example.com"])   # test_ascii
    hs = dml_headers(m)
    @test dml_get(hs, "Subject") == "Subject" && dml_get(hs, "From") == "from@example.com" && dml_get(hs, "To") == "to@example.com"
    @test m.body == "Content"
    m = EmailMessage("Subject", "Content"; from_email = "from@example.com", to = ["to@example.com", "other@example.com"])   # test_multiple_recipients
    @test dml_get(dml_headers(m), "To") == "to@example.com, other@example.com"
    m = EmailMessage("Subject", "Content"; from_email = "from@example.com", cc = ["cc@example.com"])   # test_header_omitted_for_no_to_recipients
    @test dml_get(dml_headers(m), "To") === nothing && Juango.recipients(m) == ["cc@example.com"]
    m = EmailMessage("Subject", "Content"; to = ["to@example.com", ""], cc = ["cc@example.com", ""], bcc = ["", "bcc@example.com"])   # test_recipients_with_empty_strings
    @test Juango.recipients(m) == ["to@example.com", "cc@example.com", "bcc@example.com"]
    m = EmailMessage("Subject", "Content"; from_email = "from@example.com", to = ["to@example.com"], cc = ["cc@example.com"])   # test_cc
    @test dml_get(dml_headers(m), "Cc") == "cc@example.com" && Juango.recipients(m) == ["to@example.com", "cc@example.com"]
    m = EmailMessage("Subject", "Content"; to = ["to@example.com", "other@example.com"], cc = ["cc@example.com", "cc.other@example.com"])
    @test dml_get(dml_headers(m), "Cc") == "cc@example.com, cc.other@example.com" && length(Juango.recipients(m)) == 4
    m = EmailMessage("Subject", "Content"; to = ["to@example.com"], cc = ["foo@example.com"], headers = Dict("Cc" => "override@example.com"))   # test_cc_headers
    hs = dml_headers(m)
    @test dml_get(hs, "Cc") == "override@example.com" && dml_count(hs, "Cc") == 1 && Juango.recipients(m) == ["to@example.com", "foo@example.com"]
    m = EmailMessage("Subject", "Content"; to = ["to@example.com"], headers = Dict("Cc" => "foo@example.com"))   # test_cc_in_headers_only
    @test dml_get(dml_headers(m), "Cc") == "foo@example.com" && Juango.recipients(m) == ["to@example.com"]
    m = EmailMessage("Subject", "Content"; to = ["to@example.com"], bcc = ["bcc@example.com"])   # test_bcc_not_in_headers
    hs = dml_headers(m)
    @test dml_get(hs, "Bcc") === nothing && !occursin("bcc@example.com", Juango.message_string(m)) && Juango.recipients(m) == ["to@example.com", "bcc@example.com"]
    m = EmailMessage("Subject", "Content"; to = ["to@example.com"], reply_to = ["reply_to@example.com"])   # test_reply_to
    @test dml_get(dml_headers(m), "Reply-To") == "reply_to@example.com"
    m = EmailMessage("Subject", "Content"; to = ["to@example.com"], reply_to = ["reply_to1@example.com", "reply_to2@example.com"])
    @test dml_get(dml_headers(m), "Reply-To") == "reply_to1@example.com, reply_to2@example.com"
    m = EmailMessage("Subject", "Content"; to = ["to@example.com"], reply_to = ["foo@example.com"],   # test_reply_to_header
                     headers = Dict("Reply-To" => "override@example.com"))
    @test dml_get(dml_headers(m), "Reply-To") == "override@example.com" && dml_count(dml_headers(m), "Reply-To") == 1
    m = EmailMessage("Subject", "Content"; to = ["to@example.com"], headers = Dict("Reply-To" => "reply_to@example.com"))   # test_reply_to_in_headers_only
    @test dml_get(dml_headers(m), "Reply-To") == "reply_to@example.com"
    m = EmailMessage("Subject", "Content"; from_email = "bounce@example.com", to = ["to@example.com"],   # test_multiple_message_call
                     headers = Dict("From" => "from@example.com"))
    @test dml_get(dml_headers(m), "From") == "from@example.com" && dml_get(dml_headers(m), "From") == "from@example.com"
    @test dml_count(dml_headers(m), "From") == 1                                          # test_from_header
    m = EmailMessage("Subject", "Content"; to = ["to@example.com"], headers = Dict("From" => "from@example.com"))   # test_from_in_headers_only
    @test dml_get(dml_headers(m), "From") == "from@example.com"
    m = EmailMessage("Subject", "Content"; from_email = "bounce@example.com", to = ["list-subscriber@example.com", "list-subscriber2@example.com"],
                     headers = Dict("To" => "mailing-list@example.com"))                  # test_to_header
    @test dml_get(dml_headers(m), "To") == "mailing-list@example.com" && dml_count(dml_headers(m), "To") == 1
    @test Juango.recipients(m) == ["list-subscriber@example.com", "list-subscriber2@example.com"]
    m = EmailMessage("Subject", "Content"; to = ["list-subscriber@example.com"], headers = Dict("To" => "to@example.com"))
    @test dml_get(dml_headers(m), "To") == "to@example.com"
    m = EmailMessage("Subject", "Content"; headers = Dict("To" => "to@example.com"))       # test_to_in_headers_only
    @test dml_get(dml_headers(m), "To") == "to@example.com"
    for bad in ("Subject\nInjection Test", "Subject\rInjection Test", "Subject\r\nInjection Test")   # test_header_injection
        @test_throws BadHeaderError Juango.message_string(EmailMessage(bad, "Content"; to = ["to@example.com"]))
    end
    @test_throws BadHeaderError Juango.message_string(EmailMessage("Subject", "Content"; to = ["to@example.com"], headers = Dict("X-Custom" => "a\nb")))
    @test_throws BadHeaderError Juango.message_string(EmailMessage("Subject", "Content"; to = ["to@example.com\nBcc: evil@example.com"]))
    # (#346) an envelope address with a newline would add SMTP commands: refused before any is sent
    @test_throws BadHeaderError Juango.addr_only("a@b.c>\r\nRCPT TO:<victim@x>")
    @test Juango.addr_only("Ann <ann@example.com>") == "ann@example.com"
    m = EmailMessage("Subject", "Content"; to = ["to@example.com"],                       # test_message_header_overrides
                     headers = Dict("date" => "Fri, 09 Nov 2001 01:08:47 -0000", "Message-ID" => "foo"))
    hs = dml_headers(m)
    @test dml_get(hs, "Date") == "Fri, 09 Nov 2001 01:08:47 -0000" && dml_count(hs, "Date") == 1
    @test dml_get(hs, "Message-ID") == "foo" && dml_count(hs, "Message-ID") == 1
    m = EmailMessage("Subject", "Content"; to = ["to@example.com"], headers = Dict("X-Custom" => "yes"))   # (other headers are added)
    @test dml_get(dml_headers(m), "X-Custom") == "yes"
    m = EmailMessage("Gżegżółka", "Content"; to = ["to@example.com"])                     # test_unicode_headers
    @test dml_get(dml_headers(m), "Subject") == dml_b64("Gżegżółka")
    m = EmailMessage("Subject", "Content"; from_email = "from@example.com",               # test_unicode_address_header
                     to = ["\"Firstname Sürname\" <to@example.com>", "other@example.com"])
    @test dml_get(dml_headers(m), "To") == dml_b64("Firstname Sürname") * " <to@example.com>, other@example.com"
    m = EmailMessage("Subject", "Content"; to = ["\"Sürname, Firstname\" <to@example.com>", "Firstname Sürname <other@example.com>"])
    @test dml_get(dml_headers(m), "To") == dml_b64("Sürname, Firstname") * " <to@example.com>, " * dml_b64("Firstname Sürname") * " <other@example.com>"
    m = EmailMessage("Subject", "Content"; from_email = "Fírstname Lástname <from@example.com>", to = ["Lastname, Firstname <to@example.com>"])
    hs = dml_headers(m)                                                                   # test_sanitize_address (specials quoted)
    @test dml_get(hs, "From") == dml_b64("Fírstname Lástname") * " <from@example.com>"
    @test dml_get(hs, "To") == "\"Lastname, Firstname\" <to@example.com>"
    @test Juango.format_address("A. Name <a@example.com>") == "\"A. Name\" <a@example.com>"
    @test Juango.format_address("\"Plain Name\" <a@example.com>") == "Plain Name <a@example.com>"
    @test Juango.format_address("<a@example.com>") == "a@example.com"
    m = EmailMessage(nothing, nothing; to = ["to@example.com"])                           # test_none_body
    @test m.subject == "" && m.body == ""
    for kw in (:to, :cc, :bcc, :reply_to)                                                 # test_to_argument_type (and cc, bcc, reply_to)
        e2 = try EmailMessage("Subject", "Content"; (kw => "foo@example.com",)...) catch e; e end
        @test e2 isa ArgumentError && e2.msg == "\"$kw\" argument must be a list or tuple"
    end
    @test EmailMessage("Subject", "Content"; to = ("to@example.com",)).to == ["to@example.com"]   # (a tuple is fine)

    m = EmailMessage("Subject", "Content"; to = ["to@example.com"])                       # test_attachments
    attach!(m, "an attachment.pdf", UInt8[0x25, 0x50, 0x44, 0x46], "application/pdf")
    attach!(m, "file.txt", "file content")                                                # test_attach_text_as_bytes (type guessed)
    attach!(m, "data.unknownext", "x")
    @test [a[3] for a in m.attachments] == ["application/pdf", "text/plain", "application/octet-stream"]
    s = Juango.message_string(m)
    @test occursin("Content-Type: multipart/mixed", s) && occursin("filename=\"an attachment.pdf\"", s) && occursin("Content-Type: text/plain\r\n", s)
    m = EmailMessage("Subject", "Content"; to = ["to@example.com"], attachments = [("a.html", "<p>x</p>"), ("b.bin", UInt8[1], "application/x-custom")])
    @test [a[3] for a in m.attachments] == ["text/html", "application/x-custom"]          # test_attachments_two_tuple
    dir = mktempdir(); p = joinpath(dir, "sample.csv"); write(p, "a,b")                   # test_attach_file
    m = EmailMessage("Subject", "Content"; to = ["to@example.com"])
    attach_file(m, p)
    @test m.attachments == [("sample.csv", Vector{UInt8}("a,b"), "text/csv")]
    m = EmailMultiAlternatives("Subject", "text content"; to = ["to@example.com"])        # test_alternatives
    attach_alternative!(m, "<p>html content</p>", "text/html")
    s = Juango.message_string(m)
    @test occursin("multipart/alternative", s) && occursin(Juango.base64encode("<p>html content</p>"), s) && !occursin("multipart/mixed", s)
end

@testset "django mail: sending" begin
    old = (settings.EMAIL_BACKEND, settings.ADMINS, settings.MANAGERS, settings.SERVER_EMAIL, settings.EMAIL_SUBJECT_PREFIX)
    configure!(EMAIL_BACKEND = :locmem)
    try
        empty!(outbox)                                                                    # test_send_mail (html_message)
        @test send_mail("Subject", "Content", "from@example.com", ["to@example.com"]; html_message = "<p>HTML</p>") == 1
        m = only(outbox)
        @test m.alternatives == [("<p>HTML</p>", "text/html")] && m.to == ["to@example.com"]
        empty!(outbox)                                                                    # test_send_messages_zero_sent
        @test send!(EmailMessage("Subject", "Content"; to = String[])) == 0 && isempty(outbox)
        @test send_messages(get_connection(), EmailMessage[]) == 0
        configure!(ADMINS = [("nobody", "nobody@example.com")], MANAGERS = [("nobody", "nobody@example.com")],   # test_mail_admins_and_managers
                   SERVER_EMAIL = "send_mail@example.com", EMAIL_SUBJECT_PREFIX = "[Django] ")
        empty!(outbox)
        mail_admins("Subject", "Content"); mail_managers("Subject", "Content")
        @test length(outbox) == 2 && all(m -> m.subject == "[Django] Subject" && m.to == ["nobody@example.com"] && m.from_email == "send_mail@example.com", outbox)
        empty!(outbox)                                                                    # test_html_mail_admins, test_html_mail_managers
        mail_admins("Subject", "Content"; html_message = "<p>HTML</p>"); mail_managers("Subject", "Content"; html_message = "<p>HTML</p>")
        @test all(m -> m.body == "Content" && m.alternatives == [("<p>HTML</p>", "text/html")], outbox)
        configure!(EMAIL_SUBJECT_PREFIX = "")                                             # test_manager_and_admin_mail_prefix
        empty!(outbox)
        mail_admins("Subject", "Content")
        @test only(outbox).subject == "Subject"
        configure!(ADMINS = [], MANAGERS = [])                                            # test_empty_admins
        empty!(outbox)
        @test mail_admins("hi", "there") == 0 && mail_managers("hi", "there") == 0 && isempty(outbox)
        configure!(ADMINS = ["admin@example.com"])                                        # (ADMINS as plain addresses, Django 6's form)
        mail_admins("Subject", "Content")
        @test only(outbox).to == ["admin@example.com"]

        sent = EmailMessage[]                                                             # test_connection_arg (send_mail, mail_admins, mail_managers, send_mass_mail)
        conn = get_connection(msgs -> (append!(sent, msgs); length(msgs)))
        empty!(outbox)
        configure!(ADMINS = [("a", "admin@example.com")], MANAGERS = [("m", "manager@example.com")])
        send_mail("Subject", "Content", "from@example.com", ["to@example.com"]; connection = conn)
        mail_admins("Admin message", "Content"; connection = conn)
        mail_managers("Manager message", "Content"; connection = conn)
        @test send_mass_mail([("Subject1", "Content1", "from1@example.com", ["to1@example.com"]),
                              ("Subject2", "Content2", "from2@example.com", ["to2@example.com"])]; connection = conn) == 2
        @test [m.subject for m in sent] == ["Subject", "Admin message", "Manager message", "Subject1", "Subject2"] && isempty(outbox)
    finally
        configure!(EMAIL_BACKEND = old[1], ADMINS = old[2], MANAGERS = old[3], SERVER_EMAIL = old[4], EMAIL_SUBJECT_PREFIX = old[5])
    end
end

@testset "django mail: backends" begin
    old = (settings.EMAIL_BACKEND, settings.EMAIL_FILE_PATH)
    try
        configure!(EMAIL_BACKEND = :locmem)                                               # LocmemBackendTests
        empty!(outbox)
        c1, c2 = get_connection(), get_connection()                                       # test_locmem_shared_messages
        m = EmailMessage("Subject", "Content"; from_email = "bounce@example.com", to = ["to@example.com"], headers = Dict("From" => "from@example.com"))
        send_messages(c1, [m]); send_messages(c2, [m])
        @test length(outbox) == 2
        empty!(outbox)                                                                    # test_validate_multiline_headers
        @test_throws BadHeaderError send_mail("Subject\nMultiline", "Content", "from@example.com", ["to@example.com"])
        @test isempty(outbox)

        c = get_connection(:console)                                                      # ConsoleBackendTests: test_console_stream_kwarg
        path_, io = mktemp()
        n = redirect_stdout(io) do
            send_messages(c, [EmailMessage("Subject", "Content"; from_email = "from@example.com", to = ["to@example.com"]),
                              EmailMessage("Subject2", "Content"; from_email = "from@example.com", to = ["to@example.com"])])
        end
        close(io)
        out = read(path_, String)
        @test n == 2 && occursin("Subject: Subject\r\n", out) && occursin("Subject: Subject2\r\n", out) && count("-"^79, out) == 2
        path_, io = mktemp()                                                              # test_empty_admins (nothing printed)
        override_settings(EMAIL_BACKEND = :console, ADMINS = []) do
            redirect_stdout(() -> mail_admins("hi", "there"), io)
        end
        close(io)
        @test read(path_, String) == ""

        dir = mktempdir()                                                                 # FileBackendTests: test_file_sessions
        c = get_connection(:file)
        configure!(EMAIL_FILE_PATH = dir)
        @test send_messages(c, [EmailMessage("Subject", "Content"; to = ["to@example.com"]),
                                EmailMessage("Subject 2", "Content"; to = ["to@example.com"])]) == 2
        @test length(readdir(dir)) == 1                                                   # (one file per sending)
        txt = read(joinpath(dir, only(readdir(dir))), String)
        @test occursin("Subject: Subject\r\n", txt) && occursin("Subject: Subject 2\r\n", txt)
        send_messages(c, [EmailMessage("Subject 3", "Content"; to = ["to@example.com"])])
        @test length(readdir(dir)) == 2
        notdir = joinpath(dir, "afile"); write(notdir, "x")                               # test_file_path_not_a_directory
        configure!(EMAIL_FILE_PATH = notdir)
        e = try send_messages(c, [EmailMessage("S", "C"; to = ["to@example.com"])]) catch e; e end
        @test e isa Juango.ImproperlyConfigured && occursin("exists, but is not a directory", e.msg)

        c = get_connection(:dummy)                                                        # DummyBackendTests: test_dummy_backend
        m = EmailMessage("Subject", "Content"; to = ["to@example.com"])
        @test send_messages(c, [m, m, m]) == 3
    finally
        configure!(EMAIL_BACKEND = old[1], EMAIL_FILE_PATH = old[2])
    end
    # not translated: SMTP (Django's tests run an aiosmtpd server; Juango's SMTP backend has its own
    # tests in services.jl), the email.message API (message() objects, policy, MIME parts as objects),
    # quoted-printable and 7bit/8bit body encodings (Juango sends base64), RFC 2231 attachment file names,
    # punycode for non-ASCII domains, lazy strings, EMAIL_USE_LOCALTIME and DNS_NAME
end

# (#506) MAILERS, inline parts, SMTP AUTH mechanisms and client certificates ------------------------------

@testset "django mail: MAILERS (#506)" begin
    two = Dict("default" => Dict("BACKEND" => "django.core.mail.backends.locmem.EmailBackend"),
               "custom" => Dict("BACKEND" => :locmem))
    override_settings(MAILERS = two) do
        empty!(outbox)                                                                    # EmailMessageTestsWithMailers: test_send_using
        m = EmailMessage("S", "C"; to = ["to@example.com"])
        send!(m); @test only(outbox).sent_using == "default"
        empty!(outbox); send!(m; mailer = "custom"); @test only(outbox).sent_using == "custom"
        e = try send!(m; mailer = "custom", connection = get_connection()) catch e; e end   # test_send_using_conflicts_with_connection
        @test e isa ArgumentError && e.msg == "'connection' is not compatible with 'mailer'."
        e = try send!(m; mailer = "custom", fail_silently = true) catch e; e end          # test_send_using_conflicts_with_fail_silently
        @test e isa ArgumentError && e.msg == "'fail_silently' is not compatible with 'mailer'."
        empty!(outbox)                                                                    # SendMailTestsWithMailers: test_using_arg
        send_mail("Subject", "Content", "from@example.com", ["to@example.com"]; mailer = "custom")
        @test only(outbox).sent_using == "custom"
        @test_throws ArgumentError send_mail("s", "b", "f@example.com", ["to@example.com"]; fail_silently = true, mailer = "default")
        empty!(outbox)                                                                    # SendMassMailTestsWithMailers: test_using_arg
        @test send_mass_mail([("S1", "C1", "f@example.com", ["a@example.com"]), ("S2", "C2", "f@example.com", ["b@example.com"])]; mailer = "custom") == 2
        @test [m.sent_using for m in outbox] == ["custom", "custom"]
        override_settings(ADMINS = ["admin@example.com"], MANAGERS = ["manager@example.com"]) do   # MailAdminsAndManagersTestsWithMailers: test_using_arg
            for f in (mail_admins, mail_managers)
                empty!(outbox); f("Subject", "Content"; mailer = "custom")
                @test only(outbox).sent_using == "custom"
            end
        end
        e = try send!(m; mailer = "nope") catch e; e end                                  # (an alias not configured)
        @test e isa MailerDoesNotExist && sprint(showerror, e) == "The mailer 'nope' is not configured."
        @test "custom" in mailers && !("nope" in mailers) && collect(mailers) == ["custom", "default"]
        @test get(mailers, "nope", :none) === :none && mailers["custom"].alias == "custom"   # SharedEmailBackendTests: test_create_from_mailers
    end
    empty!(outbox)                                                                        # LocmemBackendTests: test_adds_sent_using_attribute
    m = EmailMessage("S", "C"; to = ["to@example.com"])
    send_messages(Juango.MailConnection(Juango.email_backend(:locmem; alias = "custom"), false, "custom"), [m])
    @test only(outbox).sent_using == "custom"
    empty!(outbox)
    send_messages(get_connection(:locmem), [EmailMessage("S", "C"; to = ["to@example.com"])])
    @test only(outbox).sent_using === nothing

    # GetConnectionTests: test_mailers_compatibility
    override_settings(MAILERS = Dict("default" => Dict("BACKEND" => "django.core.mail.backends.smtp.EmailBackend",
                                                       "OPTIONS" => Dict("host" => "mail.example.com")),
                                     "custom" => Dict("BACKEND" => "django.core.mail.backends.locmem.EmailBackend"))) do
        c = get_connection()
        @test c.alias == "default" && !c.fail_silently
        @test get_connection(; fail_silently = true).fail_silently
        @test settings.MAILERS["default"]["OPTIONS"] == Dict("host" => "mail.example.com")
        e = try get_connection(:dummy) catch e; e end
        @test e isa ErrorException && e.msg == "get_connection(backend, ...) is not supported with MAILERS."
    end
    override_settings(MAILERS = Dict("custom" => Dict("BACKEND" => :locmem))) do         # test_mailers_compatibility_no_default_mailer
        e = try get_connection() catch e; e end
        @test e isa MailerDoesNotExist && occursin("The mailer 'default' is not configured.", sprint(showerror, e))
    end
    # without MAILERS, "default" is EMAIL_BACKEND and no other alias exists
    override_settings(EMAIL_BACKEND = :locmem) do
        @test "default" in mailers && !("custom" in mailers)
        @test_throws MailerDoesNotExist mailers["custom"]
        empty!(outbox); send!(EmailMessage("S", "C"; to = ["to@example.com"]); mailer = "default"); @test length(outbox) == 1
    end

    # backend options, checked as Django's (InvalidMailer: Juango's ImproperlyConfigured)
    errmsg(conf) = try override_settings(() -> mailers["x"], MAILERS = Dict("x" => conf)); "" catch e; e isa Juango.ImproperlyConfigured ? e.msg : string(e) end
    @test errmsg(Dict("BACKEND" => :smtp)) == "MAILERS['x']: OPTIONS must define 'host'."                     # test_host_option_required
    @test errmsg(Dict()) == "MAILERS['x']: OPTIONS must define 'host'."                                       # (BACKEND defaults to SMTP)
    @test errmsg(Dict("BACKEND" => :smtp, "OPTIONS" => Dict("host" => "h", "use_ssl" => true, "use_tls" => true))) ==   # test_ssl_tls_mutually_exclusive
          "MAILERS['x']: The 'use_ssl' and 'use_tls' OPTIONS are incompatible. Set at most one of them to True."
    @test errmsg(Dict("BACKEND" => :file)) == "MAILERS['x']: OPTIONS must define 'file_path'."                # test_file_path_option_required
    @test errmsg(Dict("BACKEND" => :locmem, "OPTIONS" => Dict("foo" => 1, "bar" => 2))) == "MAILERS['x']: Unknown options 'bar', 'foo'."   # test_unknown_kwargs_error
    @test errmsg(Dict("BACKEND" => :locmem, "OPTIONS" => Dict("alias" => "y"))) == "MAILERS['x']: OPTIONS must not define 'alias'."
    @test errmsg(Dict("BACKEND" => "myapp.NoSuchBackend")) == "MAILERS['x']: Could not find BACKEND 'myapp.NoSuchBackend'."
    @test override_settings(() -> mailers["x"].fail_silently, MAILERS = Dict("x" => Dict("BACKEND" => :dummy, "OPTIONS" => Dict("fail_silently" => true))))

    dir = mktempdir()                                                                     # FileBackendTests: test_create_from_mailers (file_path option)
    override_settings(MAILERS = Dict("default" => Dict("BACKEND" => "django.core.mail.backends.filebased.EmailBackend",
                                                       "OPTIONS" => Dict("file_path" => dir))), EMAIL_FILE_PATH = "/this/path/does/not/exist") do
        @test send_mail("Subject", "Content", "from@example.com", ["to@example.com"]) == 1
        @test length(readdir(dir)) == 1
    end
    io = IOBuffer()                                                                       # ConsoleBackendTests: test_console_stream_kwarg (stream option)
    override_settings(MAILERS = Dict("default" => Dict("BACKEND" => :console, "OPTIONS" => Dict("stream" => io)))) do
        send_mail("Subject", "Content", "from@example.com", ["to@example.com"])
    end
    @test occursin("Subject: Subject\r\n", String(take!(io)))
    sent = Any[]                                                                          # (a backend function of your own gets its OPTIONS as keywords)
    custom(msgs; region = "us") = (push!(sent, (length(msgs), region)); length(msgs))
    override_settings(MAILERS = Dict("default" => Dict("BACKEND" => custom, "OPTIONS" => Dict("region" => "eu")))) do
        send_mail("S", "C", "f@example.com", ["to@example.com"])
    end
    @test sent == [(1, "eu")]

    # the test Client keeps mail that would go out (SMTP, console) in the outbox, as Django's test runner
    override_settings(MAILERS = Dict("default" => Dict("BACKEND" => :smtp, "OPTIONS" => Dict("host" => "mail.invalid")),
                                     "files" => Dict("BACKEND" => :file, "OPTIONS" => Dict("file_path" => dir)))) do
        Client()
        @test settings.MAILERS["default"] == Dict("BACKEND" => :locmem) && settings.MAILERS["files"]["BACKEND"] === :file
        empty!(outbox); send_mail("S", "C", "f@example.com", ["to@example.com"]); @test length(outbox) == 1
    end

    # AdminEmailHandlerTest: test_sends_using_default_mailer, test_using_arg, test_no_error_when_email_not_configured
    handler_records(using_) = override_settings(ADMINS = ["admin@example.com"], MAILERS = two,
            LOGGING = Dict("handlers" => Dict("mail" => merge(Dict{String,Any}("class" => "mail_admins"), using_ === nothing ? Dict() : Dict("using" => using_))),
                           "loggers" => Dict("juango.test506" => Dict("handlers" => ["mail"], "level" => "ERROR", "propagate" => false)))) do
        empty!(outbox); log!("juango.test506", :error, "message"); [m.sent_using for m in outbox]
    end
    @test handler_records(nothing) == ["default"]
    @test handler_records("custom") == ["custom"]
    @test handler_records("nope") == String[]
end

@testset "django mail: inline parts, Date (#506)" begin
    m = EmailMessage("Subject", "Content"; to = ["to@example.com"])                       # test_attach_mime_part
    attach!(m, MIMEPart(b"GIF89a...", "image/gif"; disposition = "inline", cid = "<content-id@example.org>"))
    s = Juango.message_string(m)
    part = s[findfirst("Content-Type: image/gif", s)[1]:end]
    head = part[1:findfirst("\r\n\r\n", part)[end]]
    @test occursin("Content-Disposition: inline\r\n", head) && occursin("Content-ID: <content-id@example.org>\r\n", head)
    @test !occursin("filename", head) && occursin(Juango.base64encode(b"GIF89a..."), part) && occursin("multipart/mixed", s)
    m = EmailMessage("S", "C"; to = ["to@example.com"],                                   # (in the constructor, with a file name and headers)
                     attachments = [MIMEPart("x", "text/plain"; disposition = "attachment", filename = "a.txt", headers = ["X-Extra" => "1"])])
    s = Juango.message_string(m)
    @test occursin("Content-Type: text/plain; charset=utf-8\r\nContent-Transfer-Encoding: base64\r\nContent-Disposition: attachment; filename=\"a.txt\"\r\nX-Extra: 1\r\n", s)
    e = try attach!(m, MIMEPart("x"), "content") catch e; e end                           # (content with a MIMEPart: refused, as Django's)
    @test e isa ArgumentError && e.msg == "content and mimetype must not be given when a MIMEPart instance is provided."
    @test_throws BadHeaderError Juango.message_string(EmailMessage("S", "C"; to = ["t@example.com"], attachments = [MIMEPart("x"; cid = "<a>\r\nBcc: x")]))
    cid = make_msgid(; domain = "example.org")
    @test occursin(r"^<[^<>@]+@example\.org>$", cid) && cid != make_msgid(; domain = "example.org")

    m = EmailMessage("S", "C"; to = ["to@example.com"])                                   # test_localtime_formatting (EMAIL_USE_LOCALTIME)
    @test endswith(dml_get(dml_headers(m), "Date"), " +0000")
    off = round(Int, Dates.value(now() - now(Dates.UTC)) / 60_000)
    want = string(off < 0 ? "-" : "+", lpad(abs(off) ÷ 60, 2, '0'), lpad(abs(off) % 60, 2, '0'))
    @test override_settings(() -> endswith(dml_get(dml_headers(m), "Date"), " " * want), EMAIL_USE_LOCALTIME = true)
end

"A fake SMTP server for one connection: it offers `auth` (\"CRAM-MD5 PLAIN LOGIN\"), takes user u / password p; `tls` serves implicit TLS."
function dml_fake_smtp(; auth = "PLAIN", tls = nothing)
    TCP, TLS = Juango.TCP, Juango.TLS
    listener = TCP.listen(TCP.loopback_addr(0))
    lines = String[]
    task = @async begin
        conn = TCP.accept(listener)
        io = conn
        try
            tls === nothing || (io = TLS.server(conn, tls); TLS.handshake!(io))
            write(io, "220 fake ESMTP\r\n")
            indata, state = false, nothing
            while true
                l = readline(io)
                push!(lines, l)
                isempty(l) && eof(io) && break
                if indata
                    l == "." && (indata = false; write(io, "250 queued\r\n"))
                elseif state == :cram
                    user, digest = split(String(Juango.base64decode(l)), ' ')
                    ok = user == "u" && digest == bytes2hex(Juango.hmac_md5(Vector{UInt8}("p"), Vector{UInt8}("<1896.697170952@fake>")))
                    write(io, ok ? "235 ok\r\n" : "535 bad\r\n"); state = nothing
                elseif state == :login_user
                    write(io, String(Juango.base64decode(l)) == "u" ? "334 UGFzc3dvcmQ6\r\n" : "535 bad\r\n"); state = :login_pass
                elseif state == :login_pass
                    write(io, String(Juango.base64decode(l)) == "p" ? "235 ok\r\n" : "535 bad\r\n"); state = nothing
                elseif startswith(l, "EHLO")
                    write(io, auth === nothing ? "250 fake\r\n" : "250-fake\r\n250 AUTH $auth\r\n")
                elseif l == "AUTH CRAM-MD5"
                    write(io, "334 " * Juango.base64encode("<1896.697170952@fake>") * "\r\n"); state = :cram
                elseif l == "AUTH LOGIN"
                    write(io, "334 VXNlcm5hbWU6\r\n"); state = :login_user
                elseif startswith(l, "AUTH PLAIN ")
                    write(io, l == "AUTH PLAIN " * Juango.base64encode("\0u\0p") ? "235 ok\r\n" : "535 bad\r\n")
                elseif startswith(l, "DATA")
                    indata = true; write(io, "354 go\r\n")
                elseif startswith(l, "QUIT")
                    write(io, "221 bye\r\n"); break
                else
                    write(io, "250 ok\r\n")
                end
            end
        catch
        finally
            close(io); close(listener)
        end
    end
    Int(TCP.addr(listener).port), lines, task
end

@testset "django mail: SMTP AUTH and client certificates (#506)" begin
    smtp_mailer(port; kw...) = Dict("default" => Dict("BACKEND" => :smtp, "OPTIONS" => Dict{String,Any}("host" => "127.0.0.1", "port" => port,
                                                                                                      "timeout" => 10, (string(k) => v for (k, v) in kw)...)))
    # smtplib's order: CRAM-MD5, then PLAIN, then LOGIN, of what the server offers
    for (offered, used) in [("CRAM-MD5 PLAIN LOGIN", "AUTH CRAM-MD5"), ("LOGIN PLAIN", "AUTH PLAIN "), ("LOGIN", "AUTH LOGIN")]
        port, lines, task = dml_fake_smtp(; auth = offered)
        n = override_settings(MAILERS = smtp_mailer(port; username = "u", password = "p")) do
            send_mail("AUTH test", "hello", "from@x.io", ["to@x.io"])
        end
        wait(task)
        @test n == 1 && any(startswith(used), lines) && "Subject: AUTH test" in lines
        @test count(l -> startswith(l, "AUTH"), lines) == 1
    end
    port, lines, task = dml_fake_smtp(; auth = "CRAM-MD5 LOGIN")                          # (a wrong password: every offered mechanism is tried, then the error)
    @test_throws ErrorException override_settings(() -> send_mail("S", "C", "f@x.io", ["t@x.io"]), MAILERS = smtp_mailer(port; username = "u", password = "wrong"))
    wait(task)
    @test any(==("AUTH CRAM-MD5"), lines) && any(==("AUTH LOGIN"), lines) && !("DATA" in lines)
    port, lines, task = dml_fake_smtp(; auth = nothing)                                   # (no AUTH extension: an error, as smtplib's)
    e = try override_settings(() -> send_mail("S", "C", "f@x.io", ["t@x.io"]), MAILERS = smtp_mailer(port; username = "u", password = "p")) catch e; e end
    wait(task)
    @test e isa ErrorException && e.msg == "SMTP AUTH extension not supported by server."
    port, lines, task = dml_fake_smtp(; auth = "LOGIN")                                   # (the EMAIL_* settings without MAILERS)
    override_settings(EMAIL_BACKEND = :smtp, EMAIL_HOST = "127.0.0.1", EMAIL_PORT = port, EMAIL_HOST_USER = "u", EMAIL_HOST_PASSWORD = "p", EMAIL_TIMEOUT = 10) do
        @test send_mail("S", "C", "f@x.io", ["t@x.io"]) == 1
    end
    wait(task)
    @test "AUTH LOGIN" in lines
    @test override_settings(EMAIL_BACKEND = :smtp, EMAIL_USE_TLS = true, EMAIL_USE_SSL = true) do   # test_ssl_tls_settings_mutually_exclusive
        try send_mail("S", "C", "f@x.io", ["t@x.io"]); false catch e; e isa ArgumentError && occursin("mutually exclusive", e.msg) end
    end
    @test bytes2hex(Juango.hmac_md5(Vector{UInt8}("key"), Vector{UInt8}("The quick brown fox jumps over the lazy dog"))) ==
          "80070713463e7749b90c2dc24911e275"                                              # (HMAC-MD5's known answer)

    # ssl_certfile / ssl_keyfile: a client certificate, for a server that requires one
    if Sys.which("openssl") !== nothing
        TLS = Juango.TLS
        dir = mktempdir()
        cert, key = joinpath(dir, "cert.pem"), joinpath(dir, "key.pem")
        run(pipeline(`openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj /CN=127.0.0.1
                      -addext subjectAltName=IP:127.0.0.1 -keyout $key -out $cert`; stderr = devnull))
        both = joinpath(dir, "both.pem"); write(both, read(cert, String) * read(key, String))
        server_tls = TLS.Config(; cert_file = cert, key_file = key, client_auth = TLS.ClientAuthMode.RequireAnyClientCert)
        withenv("JULIA_SSL_CA_ROOTS_PATH" => cert) do
            port, lines, task = dml_fake_smtp(; auth = nothing, tls = server_tls)        # (no client certificate: refused)
            @test_throws Exception override_settings(() -> send_mail("S", "C", "f@x.io", ["t@x.io"]), MAILERS = smtp_mailer(port; use_ssl = true))
            wait(task)
            @test !("DATA" in lines)
            for opts in ((ssl_certfile = cert, ssl_keyfile = key), (ssl_certfile = both,))   # (the key in the chain file: ssl_keyfile left out)
                port, lines, task = dml_fake_smtp(; auth = nothing, tls = server_tls)
                @test override_settings(() -> send_mail("Cert test", "C", "f@x.io", ["t@x.io"]), MAILERS = smtp_mailer(port; use_ssl = true, opts...)) == 1
                wait(task)
                @test "Subject: Cert test" in lines
            end
            port, lines, task = dml_fake_smtp(; auth = nothing, tls = server_tls)        # (EMAIL_SSL_CERTFILE / EMAIL_SSL_KEYFILE, without MAILERS)
            override_settings(EMAIL_BACKEND = :smtp, EMAIL_HOST = "127.0.0.1", EMAIL_PORT = port, EMAIL_USE_SSL = true, EMAIL_TIMEOUT = 10,
                              EMAIL_SSL_CERTFILE = cert, EMAIL_SSL_KEYFILE = key) do
                @test send_mail("S", "C", "f@x.io", ["t@x.io"]) == 1
            end
            wait(task)
        end
    end
end
