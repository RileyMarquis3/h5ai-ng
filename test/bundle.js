// Boots the built scripts.js in jsdom against a stubbed API, so a bundle that
// cannot start in a browser fails here instead of shipping a blank page.
const assert = require('assert');
const fs = require('fs');
const {join} = require('path');
const vm = require('vm');
const {CookieJar, JSDOM, VirtualConsole} = require('jsdom');

const H5AI = join(__dirname, '../build/_h5ai');
const read_conf = name => vm.runInNewContext(`(${fs.readFileSync(join(H5AI, 'private/conf', name), 'utf8')})`);
const cookieName = 'h5ai-appearance-test';
const errors = [];
process.on('unhandledRejection', err => errors.push(err));
const wait = ms => new Promise(resolve => setTimeout(resolve, ms));

// one page load of an installation at `root`, rendered with the theme `id`
const boot = async ({url, root, id, override, cookie}) => {
    const publicHref = root + '_h5ai/public/';
    const modeIcon = `${publicHref}index.php?appearance=${id}&icon=ui%3Aview-icons`;
    const responses = {
        setup: {
            setup: {PUBLIC_HREF: publicHref, ROOT_HREF: root, H5AI_HREF: root + '_h5ai/', HAS_SERVER: true},
            options: read_conf('options.json'),
            types: read_conf('types.json'),
            theme: {},
            langs: {}
        },
        items: {items: [{href: root, time: 0, size: 0, managed: true, fetched: true}]},
        // a markdown header goes through the bundled marked
        custom: {custom: {header: {content: '# Header', type: 'md'}, footer: {content: null}}}
    };
    const appearance = {types: {}, ui: {'view-icons': modeIcon}, choices: ['light', 'dark', '0', 'default'], cookieName};

    const requests = [];
    const cookieJar = new CookieJar();
    if (cookie) {
        cookieJar.setCookieSync(cookie, url);
    }
    const virtualConsole = new VirtualConsole();
    virtualConsole.on('jsdomError', err => errors.push(err.detail || err.message));

    const html = `<!DOCTYPE html><html class="no-js" data-appearance-id="${id}" data-appearance-override="${override}">` +
        '<head></head><body id="root" class="index">' +
        '<div id="fallback-hints"></div><div id="fallback"></div><script data-module="index"></script></body></html>';
    const {window} = new JSDOM(html, {
        url,
        cookieJar,
        runScripts: 'outside-only',
        pretendToBeVisual: true,
        virtualConsole,
        beforeParse(win) {
            // jsdom has no document.domain; browsers return the host
            Reflect.defineProperty(win.document, 'domain', {value: 'localhost'});
            // jsdom has no canvas; bundled kjua probes a 2d context on load
            win.HTMLCanvasElement.prototype.getContext = () => new Proxy({}, {get: () => () => 1});
            win.HTMLCanvasElement.prototype.toDataURL = () => 'data:,';
            // jsdom has no CSS.supports; answer as a browser that meets the build target
            win.CSS = {supports: () => true};
            win.XMLHttpRequest = class {
                open() {}
                setRequestHeader() {}
                send(body) {
                    const query = JSON.parse(body);
                    requests.push(query);
                    this.readyState = 4;
                    const response = query.setup ? responses.setup : query.custom ? responses.custom : responses.items;
                    this.responseText = JSON.stringify(query.appearance ? {...response, appearance} : response);
                    setTimeout(() => this.onreadystatechange(), 0);
                }
            };
            win.XMLHttpRequest.DONE = 4;
        }
    });

    try {
        window.eval(fs.readFileSync(join(H5AI, 'public/js/scripts.js'), 'utf8'));
    } catch (err) {
        errors.push(err);
    }
    await wait(500);

    assert.deepStrictEqual(errors, [], 'bundle raised errors');
    assert.ok(requests.length && requests[0].setup, 'bundle did not request its setup');
    assert.ok(window.document.querySelector('#view'), 'bundle did not render #view');
    assert.strictEqual(window.document.querySelector('#viewmode-icons img').getAttribute('src'), modeIcon,
        'bundle did not request and apply the package icon to the view-mode button');
    assert.ok(window.document.querySelector('#content-header h1'), 'bundle did not render the markdown header');
    assert.strictEqual(requests[0].appearanceId, id, 'bundle did not pin the icons to the theme of the page');

    const buttons = Array.from(window.document.querySelectorAll('#appearance-settings button'));
    return {
        window,
        buttons,
        press: label => buttons.find(button => button.textContent === label).click(),
        pressed: () => buttons.filter(button => button.getAttribute('aria-pressed') === 'true').map(button => button.textContent),
        cookies: () => cookieJar.getCookiesSync(url)
    };
};

// jsdom cannot reload, it reports each attempt as an error; any other error of a click fails the test
const take_reloads = () => {
    const taken = errors.splice(0);
    taken.forEach(error => assert.match(String(error), /^Not implemented: navigation/, 'a click raised an error'));
    return taken.length;
};

const check_picker = async () => {
    const page = await boot({url: 'https://localhost/share/sub/', root: '/share/', id: 'dark', override: 1});
    const {document, history} = page.window;

    const block = document.querySelector('#viewmode-settings + #appearance-settings');
    assert.ok(block, 'bundle did not put the theme block right after the view block');
    const group = block.querySelector('[role="group"]');
    assert.strictEqual(document.getElementById(group.getAttribute('aria-labelledby')).textContent, 'Theme');
    assert.deepStrictEqual(page.buttons.map(button => button.textContent),
        ['Site default', 'Light', 'Dark', '0', 'default']);
    assert.ok(page.buttons.every(button => button.type === 'button'), 'theme choices are not plain buttons');
    assert.deepStrictEqual(page.pressed(), ['Dark']);

    history.replaceState(null, '', '/elsewhere/');
    page.press('0');
    await wait(50);
    assert.strictEqual(page.window.document.cookie, '', 'wrote a cookie outside the installation');
    assert.strictEqual(take_reloads(), 0, 'reloaded without a cookie scope');

    history.replaceState(null, '', '/share/sub/');
    page.press('0');
    page.press('Light');
    await wait(50);
    assert.deepStrictEqual(page.cookies().map(c => [c.key, c.value, c.path, c.maxAge, c.sameSite, c.secure, c.hostOnly]),
        [[cookieName, '0', '/share/', 34560000, 'lax', true, true]]);
    assert.strictEqual(take_reloads(), 1, 'one document must reload exactly once');
    page.window.close();
};

// the site default looks active while a stale choice is still stored
const check_reset = async () => {
    const page = await boot({url: 'http://localhost/', root: '/', id: '0', override: 0, cookie: `${cookieName}=gone; Path=/`});

    assert.deepStrictEqual(page.pressed(), ['Site default']);
    page.press('Site default');
    await wait(50);
    assert.deepStrictEqual(page.cookies().map(c => c.value), [], 'the site default did not clear the stored choice');
    assert.strictEqual(take_reloads(), 1, 'reset did not reload the page');
    page.window.close();
};

// the preview leaves selecting and copying text to the browser
const check_preview_input = async () => {
    const page = await boot({url: 'http://localhost/', root: '/', id: '0', override: 0});
    const {document, KeyboardEvent, MouseEvent} = page.window;
    const overlay = document.querySelector('#pv-overlay');
    const container = document.querySelector('#pv-container');
    const sheet = container.appendChild(document.createElement('pre'));
    sheet.id = 'pv-content-txt';

    // true when the event reached the browser with its default intact
    const passes = (el, Type, type, init) => el.dispatchEvent(new Type(type, {bubbles: true, cancelable: true, ...init}));
    const key = init => passes(overlay, KeyboardEvent, 'keydown', init);
    assert.ok(passes(sheet, MouseEvent, 'mousedown'), 'a press on the text cannot select it');
    assert.ok(!passes(container, MouseEvent, 'mousedown'), 'a press beside the text kept its default');
    assert.ok(key({keyCode: 67, ctrlKey: true}), 'Ctrl+C is blocked');
    assert.ok(key({keyCode: 67, metaKey: true}), 'Cmd+C is blocked');
    assert.ok(!key({keyCode: 37}), 'an arrow key left the preview');

    const press_and_click = (from, to) => {
        overlay.classList.remove('hidden');
        passes(from, MouseEvent, 'mousedown');
        passes(to, MouseEvent, 'click');
        return !overlay.classList.contains('hidden');
    };
    assert.ok(press_and_click(sheet, container), 'selecting past the text closed the preview');
    assert.ok(!press_and_click(container, container), 'a click on the backdrop did not close the preview');
    page.window.close();
};

check_picker().then(check_reset).then(check_preview_input).then(() => {
    assert.deepStrictEqual(errors, [], 'bundle raised errors');
    console.log('bundle boots');
}).catch(err => {
    // thrown outside the promise, so a failure ends the run although a window is still open
    setTimeout(() => {
        throw err;
    });
});
