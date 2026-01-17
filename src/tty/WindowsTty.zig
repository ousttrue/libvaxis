const std = @import("std");
const builtin = @import("builtin");
const vaxis = @import("../main.zig");

stdin: std.os.windows.HANDLE,
stdout: std.os.windows.HANDLE,

initial_codepage: c_uint,
initial_input_mode: CONSOLE_MODE_INPUT,
initial_output_mode: CONSOLE_MODE_OUTPUT,

// a buffer to write key text into
buf: [4]u8 = undefined,

/// File.Writer for efficient buffered writing
tty_writer: std.fs.File.Writer,

/// The last mouse button that was pressed. We store the previous state of button presses on each
/// mouse event so we can detect which button was released
last_mouse_button_press: u16 = 0,

const utf8_codepage: c_uint = 65001;

/// The input mode set by init
pub const input_raw_mode: CONSOLE_MODE_INPUT = .{
    .WINDOW_INPUT = 1, // resize events
    .MOUSE_INPUT = 1,
    .EXTENDED_FLAGS = 1, // allow mouse events
};

/// The output mode set by init
pub const output_raw_mode: CONSOLE_MODE_OUTPUT = .{
    .PROCESSED_OUTPUT = 1, // handle control sequences
    .VIRTUAL_TERMINAL_PROCESSING = 1, // handle ANSI sequences
    .DISABLE_NEWLINE_AUTO_RETURN = 1, // disable inserting a new line when we write at the last column
    .ENABLE_LVB_GRID_WORLDWIDE = 1, // enables reverse video and underline
};

pub fn init(buffer: []u8) !@This() {
    const stdin: std.fs.File = .stdin();
    const stdout: std.fs.File = .stdout();

    // get initial modes
    const initial_output_codepage = std.os.windows.kernel32.GetConsoleOutputCP();
    const initial_input_mode = try getConsoleMode(CONSOLE_MODE_INPUT, stdin.handle);
    const initial_output_mode = try getConsoleMode(CONSOLE_MODE_OUTPUT, stdout.handle);

    // set new modes
    if (std.os.windows.kernel32.SetConsoleOutputCP(utf8_codepage) == 0)
        return std.os.windows.unexpectedError(std.os.windows.kernel32.GetLastError());

    const this: @This() = .{
        .stdin = stdin.handle,
        .stdout = stdout.handle,
        .initial_codepage = initial_output_codepage,
        .initial_input_mode = initial_input_mode,
        .initial_output_mode = initial_output_mode,
        .tty_writer = .initStreaming(stdout, buffer),
    };

    // save a copy of this tty as the global_tty for panic handling
    // global_tty = this;

    return this;
}

pub fn deinit(this: @This()) void {
    _ = std.os.windows.kernel32.SetConsoleOutputCP(this.initial_codepage);
    setConsoleMode(this.stdin, this.initial_input_mode) catch {};
    setConsoleMode(this.stdout, this.initial_output_mode) catch {};
    std.os.windows.CloseHandle(this.stdin);
    std.os.windows.CloseHandle(this.stdout);
}

pub fn makeRaw(this: @This()) !void {
    try setConsoleMode(this.stdin, input_raw_mode);
    try setConsoleMode(this.stdout, output_raw_mode);
}

pub const CONSOLE_MODE_INPUT = packed struct(u32) {
    PROCESSED_INPUT: u1 = 0,
    LINE_INPUT: u1 = 0,
    ECHO_INPUT: u1 = 0,
    WINDOW_INPUT: u1 = 0,
    MOUSE_INPUT: u1 = 0,
    INSERT_MODE: u1 = 0,
    QUICK_EDIT_MODE: u1 = 0,
    EXTENDED_FLAGS: u1 = 0,
    AUTO_POSITION: u1 = 0,
    VIRTUAL_TERMINAL_INPUT: u1 = 0,
    _: u22 = 0,
};
pub const CONSOLE_MODE_OUTPUT = packed struct(u32) {
    PROCESSED_OUTPUT: u1 = 0,
    WRAP_AT_EOL_OUTPUT: u1 = 0,
    VIRTUAL_TERMINAL_PROCESSING: u1 = 0,
    DISABLE_NEWLINE_AUTO_RETURN: u1 = 0,
    ENABLE_LVB_GRID_WORLDWIDE: u1 = 0,
    _: u27 = 0,
};

pub fn getConsoleMode(comptime T: type, handle: std.os.windows.HANDLE) !T {
    var mode: u32 = undefined;
    if (std.os.windows.kernel32.GetConsoleMode(handle, &mode) == 0) return switch (std.os.windows.kernel32.GetLastError()) {
        .INVALID_HANDLE => error.InvalidHandle,
        else => |e| std.os.windows.unexpectedError(e),
    };
    return @bitCast(mode);
}

pub fn setConsoleMode(handle: std.os.windows.HANDLE, mode: anytype) !void {
    if (std.os.windows.kernel32.SetConsoleMode(handle, @bitCast(mode)) == 0) return switch (std.os.windows.kernel32.GetLastError()) {
        .INVALID_HANDLE => error.InvalidHandle,
        else => |e| std.os.windows.unexpectedError(e),
    };
}

pub fn writer(this: *@This()) *std.Io.Writer {
    return &this.tty_writer.interface;
}

pub fn read(this: *const @This(), buf: []u8) !usize {
    return std.posix.read(this.fd, buf);
}

pub fn nextEvent(this: *@This(), parser: *vaxis.Parser, paste_allocator: ?std.mem.Allocator) !vaxis.Event {
    // We use a loop so we can ignore certain events
    var state: EventState = .{};
    while (true) {
        var event_count: u32 = 0;
        var input_record: INPUT_RECORD = undefined;
        if (ReadConsoleInputW(this.stdin, &input_record, 1, &event_count) == 0)
            return std.os.windows.unexpectedError(std.os.windows.kernel32.GetLastError());

        if (try this.eventFromRecord(&input_record, &state, parser, paste_allocator)) |ev| {
            return ev;
        }
    }
}

pub const EventState = struct {
    ansi_buf: [128]u8 = undefined,
    ansi_idx: usize = 0,
    utf16_buf: [2]u16 = undefined,
    utf16_half: bool = false,
};

pub fn eventFromRecord(this: *@This(), record: *const INPUT_RECORD, state: *EventState, parser: *vaxis.Parser, paste_allocator: ?std.mem.Allocator) !?vaxis.Event {
    switch (record.EventType) {
        0x0001 => { // Key event
            const event = record.Event.KeyEvent;

            if (state.utf16_half) half: {
                state.utf16_half = false;
                state.utf16_buf[1] = event.uChar.UnicodeChar;
                const codepoint: u21 = std.unicode.utf16DecodeSurrogatePair(&state.utf16_buf) catch break :half;
                const n = std.unicode.utf8Encode(codepoint, &this.buf) catch return null;

                const key: vaxis.Key = .{
                    .codepoint = codepoint,
                    .base_layout_codepoint = codepoint,
                    .mods = translateMods(event.dwControlKeyState),
                    .text = this.buf[0..n],
                };

                switch (event.bKeyDown) {
                    0 => return .{ .key_release = key },
                    else => return .{ .key_press = key },
                }
            }

            const base_layout: u16 = switch (event.wVirtualKeyCode) {
                0x00 => blk: { // delivered when we get an escape sequence or a unicode codepoint
                    if (state.ansi_idx == 0 and event.uChar.AsciiChar != 27)
                        break :blk event.uChar.UnicodeChar;
                    state.ansi_buf[state.ansi_idx] = event.uChar.AsciiChar;
                    state.ansi_idx += 1;
                    if (state.ansi_idx <= 2) return null;
                    const result = try parser.parse(state.ansi_buf[0..state.ansi_idx], paste_allocator);
                    return if (result.n == 0) null else evt: {
                        state.ansi_idx = 0;
                        break :evt result.event;
                    };
                },
                0x08 => vaxis.Key.backspace,
                0x09 => vaxis.Key.tab,
                0x0D => vaxis.Key.enter,
                0x13 => vaxis.Key.pause,
                0x14 => vaxis.Key.caps_lock,
                0x1B => vaxis.Key.escape,
                0x20 => vaxis.Key.space,
                0x21 => vaxis.Key.page_up,
                0x22 => vaxis.Key.page_down,
                0x23 => vaxis.Key.end,
                0x24 => vaxis.Key.home,
                0x25 => vaxis.Key.left,
                0x26 => vaxis.Key.up,
                0x27 => vaxis.Key.right,
                0x28 => vaxis.Key.down,
                0x2c => vaxis.Key.print_screen,
                0x2d => vaxis.Key.insert,
                0x2e => vaxis.Key.delete,
                0x30...0x39 => |k| k,
                0x41...0x5a => |k| k + 0x20, // translate to lowercase
                0x5b => vaxis.Key.left_meta,
                0x5c => vaxis.Key.right_meta,
                0x60 => vaxis.Key.kp_0,
                0x61 => vaxis.Key.kp_1,
                0x62 => vaxis.Key.kp_2,
                0x63 => vaxis.Key.kp_3,
                0x64 => vaxis.Key.kp_4,
                0x65 => vaxis.Key.kp_5,
                0x66 => vaxis.Key.kp_6,
                0x67 => vaxis.Key.kp_7,
                0x68 => vaxis.Key.kp_8,
                0x69 => vaxis.Key.kp_9,
                0x6a => vaxis.Key.kp_multiply,
                0x6b => vaxis.Key.kp_add,
                0x6c => vaxis.Key.kp_separator,
                0x6d => vaxis.Key.kp_subtract,
                0x6e => vaxis.Key.kp_decimal,
                0x6f => vaxis.Key.kp_divide,
                0x70 => vaxis.Key.f1,
                0x71 => vaxis.Key.f2,
                0x72 => vaxis.Key.f3,
                0x73 => vaxis.Key.f4,
                0x74 => vaxis.Key.f5,
                0x75 => vaxis.Key.f6,
                0x76 => vaxis.Key.f8,
                0x77 => vaxis.Key.f8,
                0x78 => vaxis.Key.f9,
                0x79 => vaxis.Key.f10,
                0x7a => vaxis.Key.f11,
                0x7b => vaxis.Key.f12,
                0x7c => vaxis.Key.f13,
                0x7d => vaxis.Key.f14,
                0x7e => vaxis.Key.f15,
                0x7f => vaxis.Key.f16,
                0x80 => vaxis.Key.f17,
                0x81 => vaxis.Key.f18,
                0x82 => vaxis.Key.f19,
                0x83 => vaxis.Key.f20,
                0x84 => vaxis.Key.f21,
                0x85 => vaxis.Key.f22,
                0x86 => vaxis.Key.f23,
                0x87 => vaxis.Key.f24,
                0x90 => vaxis.Key.num_lock,
                0x91 => vaxis.Key.scroll_lock,
                0xa0 => vaxis.Key.left_shift,
                0x10 => vaxis.Key.left_shift,
                0xa1 => vaxis.Key.right_shift,
                0xa2 => vaxis.Key.left_control,
                0x11 => vaxis.Key.left_control,
                0xa3 => vaxis.Key.right_control,
                0xa4 => vaxis.Key.left_alt,
                0x12 => vaxis.Key.left_alt,
                0xa5 => vaxis.Key.right_alt,
                0xad => vaxis.Key.mute_volume,
                0xae => vaxis.Key.lower_volume,
                0xaf => vaxis.Key.raise_volume,
                0xb0 => vaxis.Key.media_track_next,
                0xb1 => vaxis.Key.media_track_previous,
                0xb2 => vaxis.Key.media_stop,
                0xb3 => vaxis.Key.media_play_pause,
                0xba => ';',
                0xbb => '+',
                0xbc => ',',
                0xbd => '-',
                0xbe => '.',
                0xbf => '/',
                0xc0 => '`',
                0xdb => '[',
                0xdc => '\\',
                0xdf => '\\',
                0xe2 => '\\',
                0xdd => ']',
                0xde => '\'',
                else => {
                    const log = std.log.scoped(.vaxis);
                    log.warn("unknown wVirtualKeyCode: 0x{x}", .{event.wVirtualKeyCode});
                    return null;
                },
            };

            if (std.unicode.utf16IsHighSurrogate(base_layout)) {
                state.utf16_buf[0] = base_layout;
                state.utf16_half = true;
                return null;
            }
            if (std.unicode.utf16IsLowSurrogate(base_layout)) {
                return null;
            }

            var codepoint: u21 = base_layout;
            var text: ?[]const u8 = null;
            switch (event.uChar.UnicodeChar) {
                0x00...0x1F => {},
                else => |cp| {
                    codepoint = cp;
                    const n = try std.unicode.utf8Encode(codepoint, &this.buf);
                    text = this.buf[0..n];
                },
            }

            const key: vaxis.Key = .{
                .codepoint = codepoint,
                .base_layout_codepoint = base_layout,
                .mods = translateMods(event.dwControlKeyState),
                .text = text,
            };

            switch (event.bKeyDown) {
                0 => return .{ .key_release = key },
                else => return .{ .key_press = key },
            }
        },
        0x0002 => { // Mouse event
            // see https://learn.microsoft.com/en-us/windows/console/mouse-event-record-str

            const event = record.Event.MouseEvent;

            // High word of dwButtonState represents mouse wheel. Positive is wheel_up, negative
            // is wheel_down
            // Low word represents button state
            const mouse_wheel_direction: i16 = blk: {
                const wheelu32: u32 = event.dwButtonState >> 16;
                const wheelu16: u16 = @truncate(wheelu32);
                break :blk @bitCast(wheelu16);
            };

            const buttons: u16 = @truncate(event.dwButtonState);
            // save the current state when we are done
            defer this.last_mouse_button_press = buttons;
            const button_xor = this.last_mouse_button_press ^ buttons;

            var event_type: vaxis.Mouse.Type = .press;
            const btn: vaxis.Mouse.Button = switch (button_xor) {
                0x0000 => blk: {
                    // Check wheel event
                    if (event.dwEventFlags & 0x0004 > 0) {
                        if (mouse_wheel_direction > 0)
                            break :blk .wheel_up
                        else
                            break :blk .wheel_down;
                    }

                    // If we have no change but one of the buttons is still pressed we have a
                    // drag event. Find out which button is held down
                    if (buttons > 0 and event.dwEventFlags & 0x0001 > 0) {
                        event_type = .drag;
                        if (buttons & 0x0001 > 0) break :blk .left;
                        if (buttons & 0x0002 > 0) break :blk .right;
                        if (buttons & 0x0004 > 0) break :blk .middle;
                        if (buttons & 0x0008 > 0) break :blk .button_8;
                        if (buttons & 0x0010 > 0) break :blk .button_9;
                    }

                    if (event.dwEventFlags & 0x0001 > 0) event_type = .motion;
                    break :blk .none;
                },
                0x0001 => blk: {
                    if (buttons & 0x0001 == 0) event_type = .release;
                    break :blk .left;
                },
                0x0002 => blk: {
                    if (buttons & 0x0002 == 0) event_type = .release;
                    break :blk .right;
                },
                0x0004 => blk: {
                    if (buttons & 0x0004 == 0) event_type = .release;
                    break :blk .middle;
                },
                0x0008 => blk: {
                    if (buttons & 0x0008 == 0) event_type = .release;
                    break :blk .button_8;
                },
                0x0010 => blk: {
                    if (buttons & 0x0010 == 0) event_type = .release;
                    break :blk .button_9;
                },
                else => {
                    std.log.warn("unknown mouse event: {}", .{event});
                    return null;
                },
            };

            const shift: u32 = 0x0010;
            const alt: u32 = 0x0001 | 0x0002;
            const ctrl: u32 = 0x0004 | 0x0008;
            const mods: vaxis.Mouse.Modifiers = .{
                .shift = event.dwControlKeyState & shift > 0,
                .alt = event.dwControlKeyState & alt > 0,
                .ctrl = event.dwControlKeyState & ctrl > 0,
            };

            const mouse: vaxis.Mouse = .{
                .col = @as(i16, @bitCast(event.dwMousePosition.X)), // Windows reports with 0 index
                .row = @as(i16, @bitCast(event.dwMousePosition.Y)), // Windows reports with 0 index
                .mods = mods,
                .type = event_type,
                .button = btn,
            };
            return .{ .mouse = mouse };
        },
        0x0004 => { // Screen resize events
            // NOTE: Even though the event comes with a size, it may not be accurate. We ask for
            // the size directly when we get this event
            var console_info: std.os.windows.CONSOLE_SCREEN_BUFFER_INFO = undefined;
            if (std.os.windows.kernel32.GetConsoleScreenBufferInfo(this.stdout, &console_info) == 0) {
                return std.os.windows.unexpectedError(std.os.windows.kernel32.GetLastError());
            }
            const window_rect = console_info.srWindow;
            const width = window_rect.Right - window_rect.Left + 1;
            const height = window_rect.Bottom - window_rect.Top + 1;
            return .{
                .winsize = .{
                    .cols = @intCast(width),
                    .rows = @intCast(height),
                    .x_pixel = 0,
                    .y_pixel = 0,
                },
            };
        },
        0x0010 => { // Focus events
            switch (record.Event.FocusEvent.bSetFocus) {
                0 => return .focus_out,
                else => return .focus_in,
            }
        },
        else => {},
    }
    return null;
}

fn translateMods(mods: u32) vaxis.Key.Modifiers {
    const left_alt: u32 = 0x0002;
    const right_alt: u32 = 0x0001;
    const left_ctrl: u32 = 0x0008;
    const right_ctrl: u32 = 0x0004;

    const caps: u32 = 0x0080;
    const num_lock: u32 = 0x0020;
    const shift: u32 = 0x0010;
    const alt: u32 = left_alt | right_alt;
    const ctrl: u32 = left_ctrl | right_ctrl;

    return .{
        .shift = mods & shift > 0,
        .alt = mods & alt > 0,
        .ctrl = mods & ctrl > 0,
        .caps_lock = mods & caps > 0,
        .num_lock = mods & num_lock > 0,
    };
}

// From gitub.com/ziglibs/zig-windows-console. Thanks :)
//
// Events
const union_unnamed_248 = extern union {
    UnicodeChar: std.os.windows.WCHAR,
    AsciiChar: std.os.windows.CHAR,
};
pub const KEY_EVENT_RECORD = extern struct {
    bKeyDown: std.os.windows.BOOL,
    wRepeatCount: std.os.windows.WORD,
    wVirtualKeyCode: std.os.windows.WORD,
    wVirtualScanCode: std.os.windows.WORD,
    uChar: union_unnamed_248,
    dwControlKeyState: std.os.windows.DWORD,
};
pub const PKEY_EVENT_RECORD = *KEY_EVENT_RECORD;

pub const MOUSE_EVENT_RECORD = extern struct {
    dwMousePosition: std.os.windows.COORD,
    dwButtonState: std.os.windows.DWORD,
    dwControlKeyState: std.os.windows.DWORD,
    dwEventFlags: std.os.windows.DWORD,
};
pub const PMOUSE_EVENT_RECORD = *MOUSE_EVENT_RECORD;

pub const WINDOW_BUFFER_SIZE_RECORD = extern struct {
    dwSize: std.os.windows.COORD,
};
pub const PWINDOW_BUFFER_SIZE_RECORD = *WINDOW_BUFFER_SIZE_RECORD;

pub const MENU_EVENT_RECORD = extern struct {
    dwCommandId: std.os.windows.UINT,
};
pub const PMENU_EVENT_RECORD = *MENU_EVENT_RECORD;

pub const FOCUS_EVENT_RECORD = extern struct {
    bSetFocus: std.os.windows.BOOL,
};
pub const PFOCUS_EVENT_RECORD = *FOCUS_EVENT_RECORD;

const union_unnamed_249 = extern union {
    KeyEvent: KEY_EVENT_RECORD,
    MouseEvent: MOUSE_EVENT_RECORD,
    WindowBufferSizeEvent: WINDOW_BUFFER_SIZE_RECORD,
    MenuEvent: MENU_EVENT_RECORD,
    FocusEvent: FOCUS_EVENT_RECORD,
};
pub const INPUT_RECORD = extern struct {
    EventType: std.os.windows.WORD,
    Event: union_unnamed_249,
};
pub const PINPUT_RECORD = *INPUT_RECORD;

pub extern "kernel32" fn ReadConsoleInputW(
    hConsoleInput: std.os.windows.HANDLE,
    lpBuffer: PINPUT_RECORD,
    nLength: std.os.windows.DWORD,
    lpNumberOfEventsRead: *std.os.windows.DWORD,
) callconv(.winapi) std.os.windows.BOOL;

pub fn getWinsize(this: @This()) !vaxis.Winsize {
    var csbi: std.os.windows.CONSOLE_SCREEN_BUFFER_INFO = undefined;
    if (std.os.windows.kernel32.GetConsoleScreenBufferInfo(this.stdout, &csbi) == 0) {
        return std.os.windows.unexpectedError(std.os.windows.kernel32.GetLastError());
    }
    return vaxis.Winsize{
        .cols = @intCast(csbi.srWindow.Right - csbi.srWindow.Left + 1),
        .rows = @intCast(csbi.srWindow.Bottom - csbi.srWindow.Top + 1),
        .x_pixel = 0,
        .y_pixel = 0,
    };
}
