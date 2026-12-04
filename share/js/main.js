var t2hui = {};

$(function() {
    t2hui.dynstyle = $('style#dynamic-style')[0].sheet;

    $("div.expander").each(function() { t2hui.apply_expander($(this)) });

    $("div.json-view").each(function() {
        var div = $(this);
        var data = div.attr('data');
        var formatter = new JSONFormatter(JSON.parse(data));
        div.append(formatter.render());
    });

    var modal = $("div#free_modal");
    var modal_body = $("div#modal_body");
    $("div#free_modal").click(function()  { modal.slideUp(function() { modal_body.empty() })});
    $("div#modal_close").click(function() { modal.slideUp(function() { modal_body.empty() })});
    $("div#modal_inner_wrap").click(function(e) { e.stopPropagation() });
});

t2hui.added_styles = {};
t2hui.add_style = function(text) {
    if (t2hui.added_styles[text]) { return; }
    t2hui.added_styles[text] = true;
    t2hui.dynstyle.insertRule(text);
}

// Times come as UTC ISO 8601 text. They are shown in the viewer's zone, with its name.
t2hui.format_time = function(iso, precise) {
    if (!iso) { return '' }

    var d = new Date(iso);
    if (isNaN(d.getTime())) { return iso }

    var pad = function(n, w) { n = '' + n; while (n.length < (w || 2)) { n = '0' + n } return n };
    var zone = d.toLocaleTimeString('en-US', {timeZoneName: 'short'}).split(' ').pop();
    var day = d.getFullYear() + '-' + pad(d.getMonth() + 1) + '-' + pad(d.getDate());

    if (precise) {
        return day + ' ' + pad(d.getHours()) + ':' + pad(d.getMinutes()) + ':' + pad(d.getSeconds()) + '.' + pad(d.getMilliseconds(), 3) + ' ' + zone;
    }

    var h = d.getHours();
    return day + ' ' + pad(h % 12 || 12) + ':' + pad(d.getMinutes()) + (h < 12 ? 'am' : 'pm') + ' ' + zone;
};

t2hui.sleep = function(ms) {
    return new Promise(resolve => setTimeout(resolve, ms));
}

t2hui.fetch = function(url, args, cb) {
    if (!args) { args = {} }

    var prog = $('<span>|</span>');

    if (!args.no_throb) {
        $('div#progress_bar').append(prog);
    }

    var last_index = 0;
    var running = false;
    var done = false;
    var iterate = async function(response) {
        if (!response) return;
        if (running) return;
        running = true;

        while(true) {
            var start = last_index;
            last_index = response.lastIndexOf("\n");

            var now = response.substring(start, last_index);
            var items = now.split("\n");
            var len = items.length;

            var counter = 0;
            var batchStart = performance.now();
            for (var i = 0; i < len; i++) {
                var json = items[i];
                if (!json) { continue }

                counter++;
                var item = JSON.parse(json);
                cb(item);

                if (performance.now() - batchStart > 16) {
                    await new Promise(function(resolve) { requestAnimationFrame(resolve) });
                    batchStart = performance.now();
                }
            };

            if (!counter) break;
        }

        running = false;
    };


    $.ajax(url + '?content-type=application/x-jsonl', {
        async: true,
        data: args.data,
        dataType: args.dataType,
        type: args.type,
        xhr: function () {
            var xhr = new window.XMLHttpRequest();

            xhr.addEventListener("progress", function(e) {
                if (!e || !e.currentTarget) return;
                iterate(e.currentTarget.response);
            });

            return xhr;
        },
        success: async function(response) {
            while (running) { await t2hui.sleep(50); }
            iterate(response);
            prog.detach();
        },
        error: function(xhr) {
            if (args.error) { args.error(xhr) }
        },
        complete: async function() {
            while (running) { await t2hui.sleep(50); }

            if (args.done) { args.done() }

            prog.detach();
        }
    });
};

// Polls url every interval ms with the JSON body() returns, and passes each
// response to handle(data, poller). A request still running skips the tick.
// If handle() calls poller.again(), the next request goes as soon as this one
// ends, without waiting for the interval.
// Once stopped, a poller never runs again and ignores a response in flight.
// If the url is gone (404) it stops, and other failures keep polling, each
// with a message.
t2hui.poll = function(url, interval, body, handle) {
    var poller = { timer: null, xhr: null, stopped: false, soon: false };

    var tick = function() {
        if (poller.stopped || poller.xhr) { return }

        poller.xhr = $.ajax(url, {
            type: 'POST',
            contentType: 'application/json',
            dataType: 'json',
            data: JSON.stringify(body()),
            success: function(data) {
                if (poller.stopped) { return }
                t2hui.poll_status(null);
                handle(data, poller);
            },
            error: function(xhr, status) {
                if (poller.stopped || status === 'abort') { return }
                if (xhr.status == 404) {
                    poller.stop();
                    t2hui.poll_status('This page no longer exists. Updates have stopped.');
                }
                else {
                    t2hui.poll_status('The last update failed. Trying again.');
                }
            },
            complete: function() {
                poller.xhr = null;
                if (poller.soon) {
                    poller.soon = false;
                    tick();
                }
            },
        });
    };

    poller.again = function() { poller.soon = true };

    poller.stop = function() {
        poller.stopped = true;
        if (poller.timer) { clearInterval(poller.timer) }
        poller.timer = null;
        if (poller.xhr) { poller.xhr.abort() }
    };

    poller.every = function(ms) {
        if (poller.stopped) { return }
        if (poller.timer) { clearInterval(poller.timer) }
        poller.timer = setInterval(tick, ms);
    };

    poller.every(interval);
    tick();

    return poller;
};

// Shows a message about live updates at the top of the page, or clears it given null.
t2hui.poll_status = function(text) {
    var box = $('div#poll_status');
    if (text === null) { box.remove(); return }

    if (!box.length) {
        box = $('<div id="poll_status" class="error_box"></div>');
        $('div#content').prepend(box);
    }
    box.text(text);
};

t2hui.apply_expander = function(exp, cb) {
    var head = exp.children('div.expander-head').first();
    var body = exp.children('div.expander-body').first();

    head.addClass('closed');
    body.addClass('closed');

    head.click(function() {
        body.slideToggle();

        head.toggleClass('open');
        head.toggleClass('closed');

        body.toggleClass('open');
        body.toggleClass('closed');
    });

    if (cb) {
        head.one('click', cb);
    }
};

t2hui.build_expander = function(title, add_class, cb) {
    var root = $('<div class="expander"></div>');
    var head = $('<div class="expander-head"><div class="expander-title">' + title + '</div></div>');
    var body = $('<div class="expander-body"></div>');

    if (add_class) {
        root.addClass(add_class);
    }

    root.append(head);
    root.append(body);
    t2hui.apply_expander(root, cb);

    return { "root": root, "head": head, "body": body };
}

t2hui.sanitize_class = function(text) {
    return text.replace(/ /g, '-').replace(/!/g, 'N');
}

t2hui.build_tooltip = function(box, text) {
    var ddd = $('<span class="tooltip-expand"><img src="/img/dotdotdot.png" /></span>');

    var tooltip;
    var locked = false;
    ddd.hover(
        function() {
            if (!tooltip) {
                locked = false;
                tooltip = $('<div class="tooltip">' + text + '</div>');
                ddd.after(tooltip)
                tooltip.hover(function() { box.removeClass('hover') });
            }
            box.removeClass('hover');
        },
        function() {
            if (tooltip && !locked) { tooltip.detach(); tooltip = null }
        }
    );

    ddd.click(function() {
        locked = !locked;
        if (tooltip && !locked) {
            tooltip.detach();
            tooltip = null;
            ddd.removeClass('locked');
        }
        else {
            ddd.addClass('locked');
        }
    });

    return ddd;
};
