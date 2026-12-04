// The filter bar of a run list. Each selector is a type-ahead multi-select
// with removable chips, and the dates are days in the viewer's zone. Changes
// collect until the viewer presses Apply, or Enter in a date box or an empty
// selector, which loads the newest page of the new list. The page's query
// string holds every filter.
t2hui.filter = {
    KINDS: ['user', 'project', 'machine', 'branch'],
    DATES: ['from', 'to'],
    LABELS: { user: 'User', project: 'Project', machine: 'Machine', branch: 'Branch', from: 'From', to: 'To (inclusive)' },
};

// Returns the filters in a query string, as URLSearchParams.
t2hui.filter.from_query = function(search) {
    var page = new URLSearchParams(search);
    var out  = new URLSearchParams();
    t2hui.filter.KINDS.concat(t2hui.filter.DATES).forEach(function(key) {
        page.getAll(key).forEach(function(val) { if (val !== '') { out.append(key, val) } });
    });
    return out;
};

// Returns the filters as the poll route takes them, with the viewer's zone for the dates.
t2hui.filter.poll_query = function(filters) {
    var query = new URLSearchParams(filters.toString());
    if (query.has('from') || query.has('to')) { query.set('tz_offset', new Date().getTimezoneOffset()) }
    return query;
};

// Fills the bar. A project or user page has its own name in that selector, and
// stays on its page while that name is the only one chosen there.
t2hui.filter.build = function(bar, filters) {
    var page_kind = bar.attr('data-kind');
    var page_name = bar.attr('data-name');

    var boxes = {};
    var dates = {};

    var button  = $('<button type="button" class="filter_apply">Apply</button>').hide();
    var changed = false;
    var mark    = function() {
        changed = true;
        button.show();
    };

    // Text typed in a selector but not picked is resolved first, as Enter
    // would. If any box has no match, the bar stays as it is.
    var busy  = false;
    var apply = function() {
        if (!changed || busy) { return }
        busy = true;

        var kinds = t2hui.filter.KINDS.filter(function(kind) { return boxes[kind] });
        var left  = kinds.length;
        var ok    = true;
        if (!left) {
            busy = false;
            go();
        }

        kinds.forEach(function(kind) {
            boxes[kind].settle(function(good) {
                ok = ok && good;
                if (--left) { return }
                busy = false;
                if (ok) { go() }
            });
        });
    };

    var go = function() {
        var path  = window.location.pathname;
        var query = new URLSearchParams();

        t2hui.filter.KINDS.forEach(function(kind) {
            if (!boxes[kind]) { return }
            var values = boxes[kind].values();
            if (kind === page_kind) {
                if (values.length === 1 && values[0] === page_name) { return }
                path = base_uri;
            }
            values.forEach(function(val) { query.append(kind, val) });
        });

        t2hui.filter.DATES.forEach(function(key) {
            if (dates[key].val()) { query.append(key, dates[key].val()) }
        });

        var q = query.toString();
        window.location.href = path + (q ? '?' + q : '');
    };

    t2hui.filter.KINDS.forEach(function(kind) {
        if (kind === 'user' && !show_user && single_user) { return }

        var initial = filters.getAll(kind);
        if (kind === page_kind && initial.indexOf(page_name) < 0) { initial.unshift(page_name) }

        // Not a label element: a click on it would press the first chip's remove button.
        boxes[kind] = t2hui.filter.build_box(kind, initial, mark, apply);
        bar.append($('<span class="filter"></span>').text(t2hui.filter.LABELS[kind]).append(boxes[kind].dom));
    });

    t2hui.filter.DATES.forEach(function(key) {
        var input = $('<input type="date" class="filter_date" />').val(filters.get(key) || '');
        var check = function() { if (input.val() !== (filters.get(key) || '')) { mark() } };

        input.on('input change', check);
        input.on('keydown', function(e) {
            if (e.key !== 'Enter') { return }
            check();
            apply();
        });

        dates[key] = input;
        bar.append($('<label class="filter"></label>').text(t2hui.filter.LABELS[key]).append(input));
    });

    button.click(apply);
    bar.append(button);
};

// Builds one selector, which shows chips for the chosen values and then a
// type-ahead input. Clicking the empty input offers values of the newest runs.
// Typing searches. Arrows and Enter pick an offer. Enter on typed text picks
// the offer that matches it ignoring case (an exact-case match first), or
// else the first offer, and settle() does the same for apply(). Tab never
// picks. Backspace in the empty input removes the last chip, and Enter there
// runs apply(). changed() runs after every pick, removal, or typed text.
t2hui.filter.build_box = function(kind, initial, changed, apply) {
    var dom   = $('<span class="filter_box"></span>');
    var chips = $('<span class="filter_chips"></span>');
    var input = $('<input type="text" class="filter_input" />').attr('aria-label', t2hui.filter.LABELS[kind]);
    var error = $('<span class="filter_error"></span>').hide();
    dom.append(chips, input, error);

    var chosen = [];
    var chip_of = {};

    // Calls cb(null) if the request fails.
    var options = function(q, cb) {
        $.ajax(base_uri + 'filter/options/' + kind, {
            data: { q: q },
            dataType: 'json',
            success: cb,
            error: function() { cb(null) },
        });
    };

    var add = function(value, label) {
        if (chosen.indexOf(value) >= 0) { return false }
        chosen.push(value);

        var chip = $('<span class="filter_chip"></span>').attr('title', value);
        var text = $('<span></span>').text(label);
        var del  = $('<button type="button" class="filter_chip_remove" title="Remove">&times;</button>');
        del.click(function() { remove(value) });
        chip.append(text, del);
        chips.append(chip);

        chip_of[value] = { chip: chip, text: text };
        return true;
    };

    var remove = function(value) {
        var i = chosen.indexOf(value);
        if (i < 0) { return }
        chosen.splice(i, 1);
        chip_of[value].chip.remove();
        delete chip_of[value];
        changed();
    };

    initial.forEach(function(value) { add(value, value) });

    // A machine's chip shows its short name, which the URL does not carry.
    if (kind === 'machine') {
        initial.forEach(function(value) {
            options(value, function(list) {
                (list || []).forEach(function(item) {
                    if (item.value === value && chip_of[value]) { chip_of[value].text.text(item.label) }
                });
            });
        });
    }

    var pick = function(value, label) {
        input.val('');
        if (add(value, label)) { changed() }
    };

    // Resolves the typed text to a chip. If it cannot, it says why in the box
    // and calls done(false).
    var settle = function(done) {
        var term = input.val();
        if (term === '') {
            done(true);
            return;
        }

        options(term, function(list) {
            if (input.val() !== term) {
                settle(done);
                return;
            }

            if (list === null) {
                error.text("Could not check '" + term + "', try again").show();
                done(false);
                return;
            }

            var lc    = term.toLowerCase();
            var same  = function(item) { return item.value === term || item.label === term };
            var close = function(item) { return item.value.toLowerCase() === lc || item.label.toLowerCase() === lc };
            var free  = list.filter(function(item) { return chosen.indexOf(item.value) < 0 });
            var item  = list.filter(same)[0] || list.filter(close)[0] || free[0];

            if (!item) {
                error.text(list.length ? "'" + term + "' is already selected" : "No match for '" + term + "'").show();
                done(false);
                return;
            }

            error.hide();
            pick(item.value, item.label);
            input.autocomplete('close');
            done(true);
        });
    };

    input.on('input', function() {
        error.hide();
        if (input.val() !== '') { changed() }
    });

    // Bound before the autocomplete's own keys, so this sees Enter and Tab first.
    input.on('keydown', function(e) {
        var widget = input.autocomplete('instance');

        if (e.key === 'Tab') {
            input.autocomplete('close');
            return;
        }

        if (e.key === 'Backspace' && input.val() === '' && chosen.length) {
            remove(chosen[chosen.length - 1]);
            return;
        }

        // The autocomplete picks the offer the arrows moved to.
        if (e.key !== 'Enter' || widget.menu.active) { return }
        e.preventDefault();

        var term = input.val();
        if (term === '') {
            apply();
            return;
        }

        input.autocomplete('close');
        settle(function() {});
    });

    input.autocomplete({
        minLength: 0,
        delay: 200,
        source: function(request, response) {
            options(request.term, function(list) {
                response((list || []).filter(function(item) { return chosen.indexOf(item.value) < 0 }));
            });
        },
        // Keep the typed text while the arrows move through the offers.
        focus: function() { return false },
        select: function(event, ui) {
            pick(ui.item.value, ui.item.label);
            return false;
        },
    });

    input.autocomplete('instance')._renderItem = function(ul, item) {
        return $('<li></li>').attr('title', item.value).append($('<div></div>').text(item.label)).appendTo(ul);
    };

    input.on('focus click', function() {
        if (input.val() === '' && !input.autocomplete('widget').is(':visible')) { input.autocomplete('search', '') }
    });

    return {
        dom: dom,
        settle: settle,
        values: function() { return chosen.slice() },
    };
};
