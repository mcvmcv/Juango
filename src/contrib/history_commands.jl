# simple-history's commands (#566): populate_history, clean_duplicate_history, clean_old_history (contrib/history.jl) ---
# (here, after core/command_args.jl, which they need)

const HISTORY_COMMAND_HINT = "Please specify a model or use the --auto option"

"The models a history command was given (`app.Model` labels), or with `--auto` every model with a history."
function history_command_models(opts)
    labels = collect(String, something(opts.models, String[]))
    if isempty(labels)
        if opts.auto
            ms = sort!(collect(keys(HISTORY_MODELS)); by = T -> (modelmeta(T).app, modelmeta(T).name))
            isempty(ms) && opts.verbosity >= 1 && println(cmd_stdout(), "No registered models were found")
            return ms
        end
        opts.verbosity >= 1 && println(cmd_stdout(), HISTORY_COMMAND_HINT)
        return Any[]
    end
    out, failing = Any[], false
    for label in labels
        app, _, name = rpartition(label, '.')
        i = isempty(app) ? nothing : findfirst(T -> (m = modelmeta(T); m.app == app && lowercase(m.name) == lowercase(name)), MODEL_LIST)
        if i === nothing
            println(cmd_stderr(), "Unable to find model < $label >"); failing = true
        elseif !has_history(MODEL_LIST[i])
            println(cmd_stderr(), "No history model found < $label >"); failing = true
        else
            push!(out, MODEL_LIST[i])
        end
    end
    failing && throw(CommandError("An invalid model was specified"))
    out
end

register_command!("populate_history"; help = "Populates the corresponding HistoricalRecords field with the current state of all instances in a model",
                  arguments = [arg("models"; nargs = "*"),
                               arg("--auto"; action = :store_true, help = "Automatically search for models with the HistoricalRecords field type"),
                               arg("--batchsize"; type = Int, default = 200, help = "Set a custom batch size when bulk inserting historical records.")]) do opts
    for T in history_command_models(opts)
        if exists(history(T))
            println(cmd_stderr(), "Existing history found, skipping model $(nameof(T))")
            continue
        end
        opts.verbosity >= 1 && println(cmd_stdout(), "Saving historical records for $(nameof(T))")
        batch = Any[]
        for o in base_objects(T)
            push!(batch, o)
            length(batch) >= opts.batchsize && (bulk_history_create(batch; batch_size = opts.batchsize, user = nothing); empty!(batch))
        end
        isempty(batch) || bulk_history_create(batch; batch_size = opts.batchsize, user = nothing)
        opts.verbosity >= 1 && println(cmd_stdout(), "Finished saving historical records for $(nameof(T))")
    end
end

register_command!("clean_duplicate_history"; help = "Scans HistoricalRecords for identical sequential entries (duplicates) in a model and deletes them.",
                  arguments = [arg("models"; nargs = "*"),
                               arg("--auto"; action = :store_true, help = "Automatically search for models with the HistoricalRecords field type"),
                               arg("-d", "--dry"; action = :store_true, help = "Dry (test) run only, no changes"),
                               arg("-m", "--minutes"; type = Int, help = "Only search the last MINUTES of history"),
                               arg("--excluded_fields"; nargs = "+", help = "List of fields to be excluded from the diff_against check"),
                               arg("--base-manager"; action = :store_true, help = "Use the base manager (all the rows, whatever the default manager filters)")]) do opts
    stop = opts.minutes === nothing ? nothing : timezone_now() - Minute(opts.minutes)
    ex = Symbol.(something(opts.excluded_fields, String[]))
    for T in history_command_models(opts)
        qs = history(T)
        stop === nothing || (qs = filter(qs; history_date__gte = stop))
        opts.verbosity >= 2 && println(cmd_stdout(), "$(nameof(T)) has $(count(qs)) historical entries")
        exists(qs) || continue
        # (the model's objects, through its default queryset, or every row with --base-manager, as simple-history's;
        # with --minutes, those with records since then)
        oqs = opts.base_manager ? base_objects(T) : objects(T)
        stop === nothing || (oqs = filter(oqs; pk__in = unique(Any[record_pk(h) for h in qs])))
        pks = Any[o.pk for o in oqs]
        deleted = 0
        atomic() do
            for pk in pks
                recs = hasfield_meta(history_model(T), :history_object_id) ? filter(history(T); history_object_id = pk) :
                       filter(history(T); (pk_fields(T)[1].name => pk,)...)
                extra = stop === nothing ? nothing : first(order_by(filter(recs; history_date__lte = stop), "-history_date", "-history_id"))
                stop === nothing || (recs = filter(recs; history_date__gte = stop))
                rs = collect(order_by(recs, "-history_date", "-history_id"))
                extra === nothing || any(r -> r.pk == extra.pk, rs) || push!(rs, extra)
                for i in 1:length(rs)-1
                    if isempty(diff_against(rs[i], rs[i+1]; excluded_fields = ex).changed_fields)
                        opts.dry || delete!(filter(typeof(rs[i]); pk = rs[i].pk))
                        deleted += 1
                    end
                end
            end
        end
        opts.verbosity >= 1 && println(cmd_stdout(), "Removed $deleted historical records for $(nameof(T))")
    end
end

register_command!("clean_old_history"; help = "Scans HistoricalRecords for old entries and deletes them.",
                  arguments = [arg("models"; nargs = "*"),
                               arg("--auto"; action = :store_true, help = "Automatically search for models with the HistoricalRecords field type"),
                               arg("--days"; type = Int, default = 30, help = "Only Keep the last X Days of history, default is 30"),
                               arg("-d", "--dry"; action = :store_true, help = "Dry (test) run only, no changes")]) do opts
    start = timezone_now() - Day(opts.days)
    for T in history_command_models(opts)
        qs = filter(history(T); history_date__lt = start)
        n = count(qs)
        opts.verbosity >= 2 && println(cmd_stdout(), "$(nameof(T)) has $n old historical entries")
        n == 0 && continue
        opts.dry || delete!(qs)
        opts.verbosity >= 1 && println(cmd_stdout(), "Removed $n historical records for $(nameof(T))")
    end
end
