// Invoke with /usr/bin/osascript -l JavaScript. See run() for CLI modes.
// This helper writes only to stdout. The caller owns backup and installation.
ObjC.import('Foundation');

const composer = 'composer.toggleDictation';
const hold = 'globalDictationHold';
const tap = 'globalDictationSingleTap';
const targetCommands = [composer, hold, tap];
const rightOption = 'RightOption';

function compact(key) {
    return key.toLowerCase().replace(/[\s_-]/g, '');
}

// These are the two spellings accepted by the Mac native modifier monitor.
function isRightOption(key) {
    return typeof key === 'string' && ['rightoption', 'rightalt'].includes(compact(key));
}

function couldClaimRightOption(key) {
    if (typeof key !== 'string') return false;
    // Include common alternative spellings, either-side Option and sequences
    // starting with the modifier. Never take one away from another command.
    const modifiers = ['rightoption', 'rightalt', 'optionright', 'altright',
        'roption', 'ralt', 'right⌥', '⌥right', 'option', 'alt', '⌥'];
    const words = key.trim().split(/\s+/);
    return modifiers.includes(compact(key)) || modifiers.includes(compact(words[0])) ||
        (words.length > 1 && modifiers.includes(compact(words[0] + words[1])));
}

function parseJSON(raw) {
    try {
        return JSON.parse(raw);
    } catch (error) {
        // Legacy state may contain private data. Do not echo malformed JSON.
        throw new Error('未能解析 JSON 檔案內容。');
    }
}

function readText(path) {
    const bytes = $.NSData.dataWithContentsOfFile($(path));
    if (bytes.isNil()) throw new Error('未能讀取設定檔案。');
    const string = $.NSString.alloc.initWithDataEncoding(bytes, $.NSUTF8StringEncoding);
    if (string.isNil()) throw new Error('設定檔案需要用 UTF-8 編碼。');
    return ObjC.unwrap(string).trim();
}

function readKeymap(path) {
    // The caller uses "-" to represent an absent file without creating it.
    if (path === '-') return [];
    const raw = readText(path);
    const rows = raw ? parseJSON(raw) : [];
    if (!Array.isArray(rows)) throw new Error('快捷鍵檔案格式應為 JSON 陣列。');
    rows.forEach((row, i) => {
        if (!row || typeof row !== 'object' || Array.isArray(row) ||
            typeof row.command !== 'string' || !row.command.trim() ||
            !(row.key === null || (typeof row.key === 'string' && row.key.trim())) ||
            (row.version !== undefined && row.version !== 1)) {
            throw new Error('無法辨認第 ' + (i + 1) + ' 項快捷鍵嘅格式。');
        }
    });
    return rows;
}

function validateAssignments(rows) {
    rows.forEach(row => {
        if (row.command === 'globalDictationToggle') {
            throw new Error('發現舊版全域聽寫設定。請先喺 Codex「鍵盤快捷鍵」確認設定。');
        }
        if (row.command.startsWith('-') && targetCommands.includes(row.command.slice(1))) {
            throw new Error('快捷鍵已被停用，需要先確認設定：' + row.command.slice(1));
        }
        if (couldClaimRightOption(row.key)) {
            if (!targetCommands.includes(row.command)) {
                throw new Error('右 Option 已經用喺 ' + row.command + '。');
            }
            if (!isRightOption(row.key)) {
                throw new Error('請先確認 ' + row.command + ' 現有嘅 Option 綁定。');
            }
        }
    });
    for (const command of [hold, tap]) {
        if (rows.filter(row => row.command === command).length > 1) {
            throw new Error(command + ' 有多項設定，請先確認想保留邊一項。');
        }
    }
    const composerRows = rows.filter(row => row.command === composer);
    if (composerRows.length > 1 && composerRows.some(row => row.key === null)) {
        throw new Error('聊天輸入框聽寫同時有啟用同停用設定，請先確認。');
    }
}

function isObject(value) {
    return value !== null && typeof value === 'object' && !Array.isArray(value);
}

function projectLegacy(path) {
    const state = parseJSON(readText(path));
    if (!isObject(state)) throw new Error('未能辨認舊版 Codex 設定格式。');
    const hints = {};
    for (const [command, key] of [[hold, 'globalDictationHotkey'], [tap, 'globalDictationToggleHotkey']]) {
        const value = state[key];
        if (value == null) continue;
        if (typeof value !== 'string' || !value.trim()) {
            throw new Error('未能辨認舊版全域聽寫快捷鍵設定。');
        }
        hints[command] = [value];
    }
    return hints;
}

function parseHints(raw) {
    const hints = parseJSON(raw);
    if (!isObject(hints) || Object.keys(hints).some(key => ![hold, tap].includes(key))) {
        throw new Error('未能辨認舊版全域聽寫快捷鍵資料。');
    }
    for (const command of [hold, tap]) {
        if (hints[command] === undefined) hints[command] = [];
        if (!Array.isArray(hints[command]) ||
            hints[command].some(key => typeof key !== 'string' || !key.trim())) {
            throw new Error('未能辨認舊版全域聽寫快捷鍵資料。');
        }
    }
    return hints;
}

function loneLegacyToggle(globals, hints) {
    return globals.length === 0 && hints[hold].length === 0 && hints[tap].length > 0;
}

function chooseGlobal(globals, hints) {
    if (loneLegacyToggle(globals, hints)) {
        // On Mac the desktop promotes the old toggle to hold when it is the
        // only stored value. Creating a tap override would undo that promotion.
        if (hints[tap].every(isRightOption)) return hold;
        throw new Error('發現舊版單鍵聽寫設定。請喺 Codex 按 ⌘/ 載入「鍵盤快捷鍵」，再重新安裝。');
    }
    const empty = [hold, tap].filter(command => !globals.some(row => row.command === command));
    const matching = empty.find(command => hints[command].length > 0 && hints[command].every(isRightOption));
    const available = matching || empty.find(command => hints[command].length === 0) ||
        [hold, tap].find(command => globals.some(row => row.command === command && row.key === null));
    if (!available) {
        throw new Error('兩項全域聽寫快捷鍵都已有設定。請先喺 Codex「鍵盤快捷鍵」揀一項綁定右 Option，再重新安裝。');
    }
    return available;
}

function merge(rows, hints) {
    validateAssignments(rows);
    const before = JSON.stringify(rows);
    const globals = rows.filter(row => row.command === hold || row.command === tap);
    if (!globals.some(row => isRightOption(row.key))) {
        const command = chooseGlobal(globals, hints);
        const disabled = globals.find(row => row.command === command);
        if (disabled) disabled.key = rightOption;
        else rows.push({command, key: rightOption});
    }
    // The native monitor normalizes RightAlt, but the in-app routing comparison
    // compares shortcut strings. Use the same spelling on both sides.
    rows.filter(row => targetCommands.includes(row.command) && isRightOption(row.key))
        .forEach(row => { row.key = rightOption; });

    const composerRows = rows.filter(row => row.command === composer);
    if (composerRows.length === 1 && composerRows[0].key === null) {
        composerRows[0].key = rightOption;
    } else if (!composerRows.some(row => row.key === rightOption)) {
        // An explicit entry replaces the desktop default keybindings.
        if (!composerRows.length) rows.push({command: composer, key: 'CmdOrCtrl+Shift+D'});
        rows.push({command: composer, key: rightOption});
    }
    return JSON.stringify(rows) === before;
}

function undoMap(before, after, prior, current) {
    const globals = before.filter(row => row.command === hold || row.command === tap);
    const suppressed = [];
    for (const command of [hold, tap]) {
        if (globals.some(row => row.command === command) ||
            !after.some(row => row.command === command && isRightOption(row.key))) continue;
        const oldKeys = command === hold && loneLegacyToggle(globals, prior) ? prior[tap] : prior[command];
        if (current[command].some(isRightOption) && !oldKeys.some(isRightOption)) {
            suppressed.push({command, key: null});
        }
    }
    return suppressed.length ? JSON.stringify(before.concat(suppressed), null, 2) : 'original';
}

function run(args) {
    const [mode, path] = args;
    if (mode === 'native-hold' && args.length === 2) {
        const rows = readKeymap(path);
        const owners = rows.filter(row => couldClaimRightOption(row.key));
        return owners.length === 1 && owners[0].command === hold && isRightOption(owners[0].key) &&
            rows.filter(row => row.command === hold).length === 1 ? 'selected' : 'other';
    }
    if (mode === 'legacy' && args.length === 2) return JSON.stringify(projectLegacy(path));
    if (mode === 'undo-map' && args.length === 5) {
        return undoMap(readKeymap(path), readKeymap(args[2]), parseHints(args[3]), parseHints(args[4]));
    }
    if (!['apply', 'check'].includes(mode) || ![2, 3].includes(args.length)) {
        throw new Error('Usage: apply|check INPUT [LEGACY_JSON], legacy FILE, or undo-map BEFORE AFTER PRIOR_JSON CURRENT_JSON');
    }
    const rows = readKeymap(path);
    const ready = merge(rows, parseHints(args.length === 3 ? args[2] : '{}'));
    return mode === 'check' ? (ready ? 'ready' : 'missing') : JSON.stringify(rows, null, 2);
}
