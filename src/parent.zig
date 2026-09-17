const std = @import("std");
const win32 = @import("win32");

pub fn findParentProcessName(buf: []u16) bool {
    const snapshot = win32.CreateToolhelp32Snapshot(
        win32.TH32CS_SNAPPROCESS,
        0,
    );

    if (snapshot == win32.INVALID_HANDLE_VALUE) {
        return false;
    }

    defer _ = win32.CloseHandle(snapshot);

    var entry: win32.PROCESSENTRY32W =
        std.mem.zeroes(win32.PROCESSENTRY32W);

    entry.dwSize = @sizeOf(win32.PROCESSENTRY32W);

    const current_pid = win32.GetCurrentProcessId();
    var parent_pid: win32.DWORD = 0;

    if (win32.Process32FirstW(snapshot, &entry) == 0) {
        return false;
    }

    while (true) {
        if (entry.th32ProcessID == current_pid) {
            parent_pid = entry.th32ParentProcessID;
            break;
        }

        if (win32.Process32NextW(snapshot, &entry) == 0) {
            return false;
        }
    }

    entry = std.mem.zeroes(win32.PROCESSENTRY32W);
    entry.dwSize = @sizeOf(win32.PROCESSENTRY32W);

    if (win32.Process32FirstW(snapshot, &entry) == 0) {
        return false;
    }

    while (true) {
        if (entry.th32ProcessID == parent_pid) {
            const name_len = std.mem.indexOfScalar(
                u16,
                entry.szExeFile[0..],
                0,
            ) orelse entry.szExeFile.len;

            for (entry.szExeFile[0..name_len+1], buf[0..name_len+1]) |char, *destination| {
                destination.* = if (char >= 'A' and char <= 'Z')
                    char + ('a' - 'A')
                    else
                    char;
            }

            return true;
        }

        if (win32.Process32NextW(snapshot, &entry) == 0) {
            return false;
        }
    }
}
