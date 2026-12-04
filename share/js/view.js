// Run lists and a run's jobs poll every 15 seconds. A running job polls every
// 2 seconds. Polling stops when nothing shown can change any more.
t2hui.view = {
    LIST_INTERVAL: 15000,
    LIVE_INTERVAL: 2000,
};

$(function() {
    var runs   = $('div#run_list');
    var jobs   = $('div#job_list');
    var events = $('div#event_list');

    var state = { cursor: {} };

    // A page of older or newer runs is named in the URL, so reloads and links keep it.
    var page   = new URLSearchParams(window.location.search);
    var before = page.get('before');
    var after  = page.get('after');

    // A run list's filters are in the URL too, and every page and poll of the list carries them.
    var bar     = $('div#run_filters');
    var filters = bar.length ? t2hui.filter.from_query(window.location.search) : new URLSearchParams();
    if (bar.length) { t2hui.filter.build(bar, filters) }

    var with_query = function(base, extra) {
        var q = [base.toString(), extra].filter(function(part) { return part }).join('&');
        return q ? '?' + q : '';
    };
    var page_url = function(extra) { return window.location.pathname + with_query(filters, extra) };
    var poll_url = function(extra) { return poll_uri + with_query(t2hui.filter.poll_query(filters), extra) };

    // The run table puts a run newer than any it shows at the top, so after the
    // first page new runs are rendered oldest first.
    var render_runs = function(list, oldest_first) {
        if (oldest_first) { list = list.slice().reverse() }
        list.forEach(function(run) {
            state.run = run;
            if (!state.run_table) {
                state.run_table = t2hui.runtable.build_table();
                runs.append(state.run_table.render());
            }
            state.run_table.render_item(run, run.run_id);
        });
    };

    var render_jobs = function(list) {
        list.forEach(function(job) {
            state.job = job;
            if (!state.job_table) {
                state.job_table = t2hui.jobtable.build_table(state.run);
                jobs.append(state.job_table.render());
            }
            state.job_table.render_item(job, job.job_key);
        });
    };

    var render_events = function(list) {
        list.forEach(function(event) {
            event.run_id  = state.run.run_id;
            event.job_key = state.job.job_key;
            if (!state.event_table) {
                state.event_controls = t2hui.eventtable.build_controls(state.run, state.job);
                state.event_table    = t2hui.eventtable.build_table(state.run, state.job, state.event_controls);

                events.append(state.event_controls.dom);
                events.append(state.event_table.render());

                if (state.job.status == 'running' || state.job.status == 'pending') {
                    events.addClass('live');
                }
            }
            state.event_table.render_item(event, event.event_id);
        });
    };

    var finish = function() {
        if (state.run_table) { state.run_table.make_sortable() }
        if (state.job_table) { state.job_table.make_sortable() }
        events.removeClass('live');
    };

    var handle = function(data, p) {
        ['run', 'job'].forEach(function(kind) {
            var set = data[kind];
            if (!set) { return }

            if (kind === 'run') {
                // Rebuilding the sortable table costs, so only a poll that changed it does.
                var first  = !state.run_table;
                var resort = state.list && (set.items.length || set.changed.length);
                if (resort && state.run_table) { state.run_table.unsortable() }
                render_runs(set.items, !first);
                render_runs(set.changed);
                if (resort && state.run_table) { state.run_table.make_sortable() }
            }
            else {
                render_jobs(set.items.concat(set.changed));
            }

            state.cursor[kind] = { since: set.since, track: set.track };
        });

        if (data.event) {
            render_events(data.event.items);
            state.cursor.event = { since: data.event.since, top: data.event.top };

            // Events come in pages. Ask for the next one now.
            if (data.event.more) {
                p.again();
                return;
            }
        }

        if (data.run && data.run.more !== undefined && !state.pager) {
            state.pager = true;
            add_pager(data.run);
        }

        // A run list keeps polling for new runs.
        if (state.list) { return }

        if (!data.unfinished) {
            p.stop();
            finish();
            return;
        }

        // A running job's output is live. Anything else changes slowly.
        var running = data.job && data.event && Object.keys(data.job.track).length;
        var want    = running ? t2hui.view.LIVE_INTERVAL : t2hui.view.LIST_INTERVAL;
        if (state.interval !== want) {
            state.interval = want;
            p.every(want);
        }
    };

    var go = function(query) { window.location.href = page_url(query) };

    var add_pager = function(set) {
        var oldest = null;
        var newest = null;
        set.items.forEach(function(run) {
            if (oldest === null || run.run_ord < oldest) { oldest = run.run_ord }
            if (newest === null || run.run_ord > newest) { newest = run.run_ord }
        });

        var pager = $('<div class="run_pager"></div>');
        var newer = $('<button>&lt; Newer</button>');
        var older = $('<button>Older &gt;</button>');

        if (!set.newer) { newer.prop('disabled', true) }
        if (!set.more || oldest === null) { older.prop('disabled', true) }

        // From an empty page, Newer goes to the newest page.
        newer.click(function() { go(newest === null ? '' : 'after=' + newest) });
        older.click(function() { go('before=' + oldest) });

        pager.append(newer, older);
        runs.after(pager);
    };

    // The newest page, and any run or job, updates live.
    var live = function() {
        state.interval = t2hui.view.LIST_INTERVAL;
        t2hui.poll(poll_url(''), state.interval, function() { return state.cursor }, function(data, p) {
            if (state.list === undefined) { state.list = data.run && data.run.more !== undefined }
            handle(data, p);
        });
    };

    if (!before && !after) {
        live();
        return;
    }

    $.ajax(poll_url(before ? 'before=' + encodeURIComponent(before) : 'after=' + encodeURIComponent(after)), {
        dataType: 'json',
        success: function(data) {
            // A page with nothing newer is the newest page.
            if (!data.run.newer) {
                history.replaceState(null, '', page_url(''));
                live();
                return;
            }

            render_runs(data.run.items);
            add_pager(data.run);
            finish();
        },
        error: function() {
            t2hui.poll_status('Could not load this page of runs.');
        },
    });
});
