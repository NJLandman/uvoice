/* uVoice - local speech-to-text service
 * NJ Landman
 *
 * Uses Microsoft VibeASR.cpp / VibeVoice-ASR-BitNet (MIT License).
 * This wrapper is also released under the MIT License.
 *
 * Binds only to 127.0.0.1. Does not send telemetry. Temporary audio
 * is deleted after each request.
 */
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#define _CRT_SECURE_NO_WARNINGS
#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>
#include <wincrypt.h>
#include <algorithm>
#include <atomic>
#include <cctype>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <fstream>
#include <mutex>
#include <sstream>
#include <string>
#include <thread>
#include <vector>

#pragma comment(lib, "ws2_32.lib")

namespace {

const char *kAppName = "uVoice";
const unsigned short kDefaultPort = 8765;
const size_t kHardMaxUpload = 50 * 1024 * 1024;
const size_t kMaxHeaderBytes = 16 * 1024;
const int kTranscribeTimeoutMs = 10 * 60 * 1000;

std::string g_root;
std::string g_token;
unsigned short g_port = kDefaultPort;
int g_threads = 4;
size_t g_max_upload = kHardMaxUpload;
std::atomic<bool> g_ready{false};
std::atomic<bool> g_stop{false};
std::atomic<bool> g_busy{false};
SOCKET g_listen = INVALID_SOCKET;
HANDLE g_job = NULL;
HANDLE g_child = NULL;
HANDLE g_child_in = NULL;   // write
HANDLE g_child_out = NULL;  // read
HANDLE g_child_err = NULL;  // read
std::mutex g_engine_mu;
std::mutex g_stderr_mu;
std::string g_last_timing; // last stderr timing line
std::string g_log_path;

std::string now_stamp() {
    SYSTEMTIME st;
    GetLocalTime(&st);
    char buf[64];
    std::snprintf(buf, sizeof(buf),
        "%04d-%02d-%02d %02d:%02d:%02d",
        st.wYear, st.wMonth, st.wDay, st.wHour, st.wMinute, st.wSecond);
    return buf;
}

void log_line(const std::string &msg) {
    std::string line = "[" + now_stamp() + " +02:00] " + msg + "\r\n";
    if (!g_log_path.empty()) {
        HANDLE h = CreateFileA(g_log_path.c_str(), FILE_APPEND_DATA, FILE_SHARE_READ | FILE_SHARE_WRITE,
                               NULL, OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
        if (h != INVALID_HANDLE_VALUE) {
            DWORD w = 0;
            WriteFile(h, line.data(), (DWORD)line.size(), &w, NULL);
            CloseHandle(h);
        }
    }
    fwrite(line.data(), 1, line.size(), stderr);
    fflush(stderr);
}

std::string exe_dir() {
    char path[MAX_PATH];
    DWORD n = GetModuleFileNameA(NULL, path, MAX_PATH);
    if (n == 0 || n >= MAX_PATH) return ".";
    std::string s(path, n);
    size_t p = s.find_last_of("\\/");
    return (p == std::string::npos) ? "." : s.substr(0, p);
}

std::string join_path(const std::string &a, const std::string &b) {
    if (a.empty()) return b;
    char c = a.back();
    if (c == '\\' || c == '/') return a + b;
    return a + "\\" + b;
}

bool dir_exists(const std::string &p) {
    DWORD a = GetFileAttributesA(p.c_str());
    return a != INVALID_FILE_ATTRIBUTES && (a & FILE_ATTRIBUTE_DIRECTORY);
}

bool file_exists(const std::string &p) {
    DWORD a = GetFileAttributesA(p.c_str());
    return a != INVALID_FILE_ATTRIBUTES && !(a & FILE_ATTRIBUTE_DIRECTORY);
}

void ensure_dir(const std::string &p) {
    if (!dir_exists(p)) CreateDirectoryA(p.c_str(), NULL);
}

std::string read_file(const std::string &path) {
    std::ifstream in(path, std::ios::binary);
    if (!in) return {};
    std::ostringstream ss;
    ss << in.rdbuf();
    return ss.str();
}

std::string json_string_value(const std::string &json, const std::string &key, const std::string &def) {
    std::string pat = "\"" + key + "\"";
    size_t p = json.find(pat);
    if (p == std::string::npos) return def;
    p = json.find(':', p + pat.size());
    if (p == std::string::npos) return def;
    p++;
    while (p < json.size() && std::isspace((unsigned char)json[p])) p++;
    if (p >= json.size()) return def;
    if (json[p] == '"') {
        p++;
        std::string out;
        while (p < json.size() && json[p] != '"') {
            if (json[p] == '\\' && p + 1 < json.size()) {
                out.push_back(json[p + 1]);
                p += 2;
            } else {
                out.push_back(json[p++]);
            }
        }
        return out;
    }
    size_t e = p;
    while (e < json.size() && !std::isspace((unsigned char)json[e]) && json[e] != ',' && json[e] != '}') e++;
    return json.substr(p, e - p);
}

void load_config() {
    std::string path = join_path(g_root, "uvoice.json");
    if (!file_exists(path)) return;
    std::string j = read_file(path);
    std::string port = json_string_value(j, "port", "");
    if (!port.empty()) {
        int p = std::atoi(port.c_str());
        if (p > 0 && p < 65536) g_port = (unsigned short)p;
    }
    std::string tok = json_string_value(j, "token", "");
    g_token = tok;
    std::string th = json_string_value(j, "threads", "");
    if (!th.empty()) {
        int t = std::atoi(th.c_str());
        if (t >= 1 && t <= 32) g_threads = t;
    }
    std::string mx = json_string_value(j, "max_upload_bytes", "");
    if (!mx.empty()) {
        unsigned long long v = std::strtoull(mx.c_str(), NULL, 10);
        if (v > 0) g_max_upload = (size_t)std::min<unsigned long long>(v, kHardMaxUpload);
    }
    // Host is forced to 127.0.0.1; a config value cannot change it.
}

std::string json_escape(const std::string &s) {
    std::string o;
    o.reserve(s.size() + 8);
    for (unsigned char c : s) {
        switch (c) {
        case '\\': o += "\\\\"; break;
        case '"': o += "\\\""; break;
        case '\n': o += "\\n"; break;
        case '\r': o += "\\r"; break;
        case '\t': o += "\\t"; break;
        default:
            if (c < 0x20) {
                char b[8];
                std::snprintf(b, sizeof(b), "\\u%04x", c);
                o += b;
            } else {
                o.push_back((char)c);
            }
        }
    }
    return o;
}

std::string to_lower(std::string s) {
    for (char &c : s) c = (char)std::tolower((unsigned char)c);
    return s;
}

void trim_inplace(std::string &s) {
    size_t a = 0;
    while (a < s.size() && std::isspace((unsigned char)s[a])) a++;
    size_t b = s.size();
    while (b > a && std::isspace((unsigned char)s[b - 1])) b--;
    s = s.substr(a, b - a);
}

/* Detect WAV or MP3 from magic bytes. Returns extension including the dot, or empty. */
std::string sniff_audio(const std::vector<char> &buf) {
    if (buf.size() >= 12 &&
        std::memcmp(buf.data(), "RIFF", 4) == 0 &&
        std::memcmp(buf.data() + 8, "WAVE", 4) == 0) {
        return ".wav";
    }
    if (buf.size() >= 3 && std::memcmp(buf.data(), "ID3", 3) == 0) return ".mp3";
    if (buf.size() >= 2) {
        unsigned char b0 = (unsigned char)buf[0];
        unsigned char b1 = (unsigned char)buf[1];
        if (b0 == 0xFF && (b1 & 0xE0) == 0xE0) return ".mp3";
    }
    return {};
}

std::string random_hex(int nbytes) {
    unsigned char raw[32];
    if (nbytes > 32) nbytes = 32;
    HCRYPTPROV prov = 0;
    if (CryptAcquireContextA(&prov, NULL, NULL, PROV_RSA_FULL, CRYPT_VERIFYCONTEXT)) {
        CryptGenRandom(prov, nbytes, raw);
        CryptReleaseContext(prov, 0);
    } else {
        LARGE_INTEGER q;
        QueryPerformanceCounter(&q);
        for (int i = 0; i < nbytes; i++) raw[i] = (unsigned char)(q.QuadPart * (i + 1) * 1103515245u);
    }
    static const char *hex = "0123456789abcdef";
    std::string s;
    s.resize(nbytes * 2);
    for (int i = 0; i < nbytes; i++) {
        s[i * 2] = hex[raw[i] >> 4];
        s[i * 2 + 1] = hex[raw[i] & 0xF];
    }
    return s;
}

bool write_all_file(const std::string &path, const char *data, size_t n) {
    HANDLE h = CreateFileA(path.c_str(), GENERIC_WRITE, 0, NULL, CREATE_NEW, FILE_ATTRIBUTE_TEMPORARY, NULL);
    if (h == INVALID_HANDLE_VALUE) return false;
    size_t off = 0;
    while (off < n) {
        DWORD chunk = (DWORD)std::min<size_t>(n - off, 1024 * 1024);
        DWORD w = 0;
        if (!WriteFile(h, data + off, chunk, &w, NULL) || w == 0) {
            CloseHandle(h);
            DeleteFileA(path.c_str());
            return false;
        }
        off += w;
    }
    FlushFileBuffers(h);
    CloseHandle(h);
    return true;
}

struct TempFile {
    std::string path;
    ~TempFile() {
        if (!path.empty()) {
            DeleteFileA(path.c_str());
            path.clear();
        }
    }
};

bool pipe_write_line(HANDLE h, const std::string &line) {
    std::string s = line + "\n";
    size_t off = 0;
    while (off < s.size()) {
        DWORD w = 0;
        if (!WriteFile(h, s.data() + off, (DWORD)(s.size() - off), &w, NULL)) return false;
        if (w == 0) return false;
        off += w;
    }
    return true;
}

/* Read stdout until a line that is exactly ---END---. */
bool read_until_end(HANDLE h, std::string &text, int timeout_ms) {
    text.clear();
    std::string acc;
    char buf[4096];
    DWORD start = GetTickCount();
    for (;;) {
        if ((int)(GetTickCount() - start) > timeout_ms) return false;
        DWORD avail = 0;
        if (!PeekNamedPipe(h, NULL, 0, NULL, &avail, NULL)) return false;
        if (avail == 0) {
            DWORD st = 0;
            if (g_child && GetExitCodeProcess(g_child, &st) && st != STILL_ACTIVE) return false;
            Sleep(15);
            continue;
        }
        DWORD to_read = std::min<DWORD>(avail, sizeof(buf));
        DWORD r = 0;
        if (!ReadFile(h, buf, to_read, &r, NULL) || r == 0) return false;
        acc.append(buf, r);
        for (;;) {
            size_t nl = acc.find('\n');
            if (nl == std::string::npos) break;
            std::string line = acc.substr(0, nl);
            acc.erase(0, nl + 1);
            if (!line.empty() && line.back() == '\r') line.pop_back();
            if (line == "---END---") return true;
            if (line.rfind("[ERROR]", 0) == 0) {
                text = line;
                // still wait for ---END--- if it arrives in acc; otherwise return error now
                // keep reading until END or a short grace
                continue;
            }
            if (!text.empty()) text.push_back('\n');
            text += line;
        }
    }
}

void stderr_reader() {
    char buf[2048];
    std::string acc;
    while (!g_stop.load()) {
        DWORD avail = 0;
        if (!g_child_err || !PeekNamedPipe(g_child_err, NULL, 0, NULL, &avail, NULL)) {
            Sleep(50);
            if (g_stop.load()) break;
            continue;
        }
        if (avail == 0) {
            Sleep(20);
            continue;
        }
        DWORD r = 0;
        DWORD to_read = std::min<DWORD>(avail, sizeof(buf));
        if (!ReadFile(g_child_err, buf, to_read, &r, NULL) || r == 0) {
            Sleep(20);
            continue;
        }
        acc.append(buf, r);
        size_t nl;
        while ((nl = acc.find('\n')) != std::string::npos) {
            std::string line = acc.substr(0, nl);
            acc.erase(0, nl + 1);
            if (!line.empty() && line.back() == '\r') line.pop_back();
            if (line.find("RTF:") != std::string::npos || line.find("Audio:") != std::string::npos) {
                std::lock_guard<std::mutex> lk(g_stderr_mu);
                g_last_timing = line;
            }
            // Keep a compact engine log; do not write audio content here.
            if (line.find("[Init]") != std::string::npos ||
                line.find("[Server]") != std::string::npos ||
                line.find("RTF:") != std::string::npos ||
                line.find("Error") != std::string::npos) {
                log_line("engine: " + line);
            }
        }
    }
}

bool spawn_engine() {
    std::string bin = join_path(join_path(join_path(join_path(g_root, "src"), "VibeASR.cpp"), "build"), "bin");
    std::string exe = join_path(bin, "asr_stream_server.exe");
    std::string vae = join_path(join_path(g_root, "models"), "vibeasr-vae-encoder-i8_s.gguf");
    std::string lm  = join_path(join_path(g_root, "models"), "vibeasr-lm-i2_s-embed-q6_k.gguf");
    if (!file_exists(exe) || !file_exists(vae) || !file_exists(lm)) {
        log_line("Missing engine or model files.");
        return false;
    }

    SECURITY_ATTRIBUTES sa{};
    sa.nLength = sizeof(sa);
    sa.bInheritHandle = TRUE;
    HANDLE in_r = NULL, in_w = NULL, out_r = NULL, out_w = NULL, err_r = NULL, err_w = NULL;
    if (!CreatePipe(&in_r, &in_w, &sa, 0) ||
        !CreatePipe(&out_r, &out_w, &sa, 0) ||
        !CreatePipe(&err_r, &err_w, &sa, 0)) {
        log_line("CreatePipe failed.");
        return false;
    }
    SetHandleInformation(in_w, HANDLE_FLAG_INHERIT, 0);
    SetHandleInformation(out_r, HANDLE_FLAG_INHERIT, 0);
    SetHandleInformation(err_r, HANDLE_FLAG_INHERIT, 0);

    std::ostringstream cmd;
    cmd << '"' << exe << '"'
        << " --vae-model \"" << vae << "\""
        << " --lm-model \"" << lm << "\""
        << " -t " << g_threads
        << " --greedy --no-token-stream";
    std::string cmd_s = cmd.str();
    std::vector<char> cmd_buf(cmd_s.begin(), cmd_s.end());
    cmd_buf.push_back('\0');

    std::string path_env;
    {
        char cur[32767];
        DWORD n = GetEnvironmentVariableA("PATH", cur, sizeof(cur));
        std::string tools = join_path(join_path(g_root, "tools"), "w64devkit\\bin");
        if (n > 0 && n < sizeof(cur)) path_env = std::string("PATH=") + tools + ";" + cur;
        else path_env = std::string("PATH=") + tools;
    }
    std::vector<char> env;
    env.insert(env.end(), path_env.begin(), path_env.end());
    env.push_back('\0');
    env.push_back('\0');

    STARTUPINFOA si{};
    si.cb = sizeof(si);
    si.dwFlags = STARTF_USESTDHANDLES | STARTF_USESHOWWINDOW;
    si.wShowWindow = SW_HIDE;
    si.hStdInput = in_r;
    si.hStdOutput = out_w;
    si.hStdError = err_w;

    PROCESS_INFORMATION pi{};
    std::string cwd = bin;
    BOOL ok = CreateProcessA(
        exe.c_str(), cmd_buf.data(), NULL, NULL, TRUE,
        CREATE_NO_WINDOW | CREATE_SUSPENDED | CREATE_BREAKAWAY_FROM_JOB,
        env.data(), cwd.c_str(), &si, &pi);

    CloseHandle(in_r);
    CloseHandle(out_w);
    CloseHandle(err_w);

    if (!ok) {
        log_line("CreateProcess failed for asr_stream_server.exe, error " + std::to_string(GetLastError()));
        CloseHandle(in_w);
        CloseHandle(out_r);
        CloseHandle(err_r);
        return false;
    }

    if (g_job) {
        if (!AssignProcessToJobObject(g_job, pi.hProcess)) {
            log_line("AssignProcessToJobObject failed, error " + std::to_string(GetLastError()));
        }
    }
    ResumeThread(pi.hThread);
    CloseHandle(pi.hThread);

    g_child = pi.hProcess;
    g_child_in = in_w;
    g_child_out = out_r;
    g_child_err = err_r;

    std::thread(stderr_reader).detach();

    // Wait for ---READY---
    DWORD start = GetTickCount();
    std::string acc;
    char buf[1024];
    while ((int)(GetTickCount() - start) < 120000) {
        DWORD st = 0;
        if (GetExitCodeProcess(g_child, &st) && st != STILL_ACTIVE) {
            log_line("Engine exited during startup.");
            return false;
        }
        DWORD avail = 0;
        if (PeekNamedPipe(g_child_out, NULL, 0, NULL, &avail, NULL) && avail > 0) {
            DWORD r = 0;
            DWORD to_read = std::min<DWORD>(avail, sizeof(buf));
            if (ReadFile(g_child_out, buf, to_read, &r, NULL) && r > 0) {
                acc.append(buf, r);
                if (acc.find("---READY---") != std::string::npos) {
                    log_line("Engine ready.");
                    return true;
                }
            }
        } else {
            Sleep(20);
        }
    }
    log_line("Timed out waiting for engine READY.");
    return false;
}

void stop_engine() {
    g_stop.store(true);
    if (g_child_in) {
        pipe_write_line(g_child_in, "EXIT");
    }
    if (g_child) {
        if (WaitForSingleObject(g_child, 5000) != WAIT_OBJECT_0) {
            TerminateProcess(g_child, 1);
            WaitForSingleObject(g_child, 2000);
        }
        CloseHandle(g_child);
        g_child = NULL;
    }
    auto close_h = [](HANDLE &h) {
        if (h) { CloseHandle(h); h = NULL; }
    };
    close_h(g_child_in);
    close_h(g_child_out);
    close_h(g_child_err);
}

bool parse_timing(const std::string &line, double &seconds, double &rtf) {
    seconds = 0;
    rtf = 0;
    // Example: "  Audio: 11.00s | Tokens: 29 | RTF: 1.2728 | ..."
    auto find_num_after = [&](const char *key) -> double {
        size_t p = line.find(key);
        if (p == std::string::npos) return 0;
        p += std::strlen(key);
        while (p < line.size() && (line[p] == ' ' || line[p] == '\t')) p++;
        return std::atof(line.c_str() + p);
    };
    seconds = find_num_after("Audio:");
    rtf = find_num_after("RTF:");
    return seconds > 0;
}

struct TranscribeResult {
    bool ok = false;
    int http = 500;
    std::string text;
    double seconds = 0;
    double rtf = 0;
    std::string error;
};

TranscribeResult transcribe_file(const std::string &path) {
    TranscribeResult r;
    std::lock_guard<std::mutex> lk(g_engine_mu);
    if (!g_ready.load() || !g_child_in || !g_child_out) {
        r.error = "not ready";
        r.http = 503;
        return r;
    }
    {
        std::lock_guard<std::mutex> tlk(g_stderr_mu);
        g_last_timing.clear();
    }
    if (!pipe_write_line(g_child_in, path)) {
        r.error = "engine write failed";
        return r;
    }
    std::string text;
    if (!read_until_end(g_child_out, text, kTranscribeTimeoutMs)) {
        r.error = "engine timeout or pipe closed";
        return r;
    }
    trim_inplace(text);
    if (text.rfind("[ERROR]", 0) == 0) {
        r.error = text;
        r.http = 400;
        return r;
    }
    std::string timing;
    {
        std::lock_guard<std::mutex> tlk(g_stderr_mu);
        timing = g_last_timing;
    }
    // Stderr timing can arrive a moment after ---END---. Wait briefly for it.
    DWORD tw0 = GetTickCount();
    while ((int)(GetTickCount() - tw0) < 2000) {
        {
            std::lock_guard<std::mutex> tlk(g_stderr_mu);
            timing = g_last_timing;
        }
        if (parse_timing(timing, r.seconds, r.rtf)) break;
        Sleep(20);
    }
    r.text = text;
    r.ok = true;
    r.http = 200;
    return r;
}

/* ---- HTTP ---- */

struct HeaderMap {
    std::vector<std::pair<std::string, std::string>> items;
    std::string get(const std::string &k) const {
        std::string lk = to_lower(k);
        for (auto &it : items) if (it.first == lk) return it.second;
        return {};
    }
};

bool recv_n(SOCKET s, char *buf, size_t n, int timeout_ms) {
    DWORD start = GetTickCount();
    size_t off = 0;
    while (off < n) {
        if ((int)(GetTickCount() - start) > timeout_ms) return false;
        TIMEVAL tv{1, 0};
        fd_set rfds;
        FD_ZERO(&rfds);
        FD_SET(s, &rfds);
        int sel = select(0, &rfds, NULL, NULL, &tv);
        if (sel <= 0) continue;
        int r = recv(s, buf + off, (int)(n - off), 0);
        if (r <= 0) return false;
        off += (size_t)r;
    }
    return true;
}

void send_all(SOCKET s, const char *data, size_t n) {
    size_t off = 0;
    while (off < n) {
        int w = send(s, data + off, (int)(n - off), 0);
        if (w <= 0) return;
        off += (size_t)w;
    }
}

void send_response(SOCKET s, int code, const char *status, const std::string &body, const char *ctype = "application/json; charset=utf-8") {
    std::ostringstream o;
    o << "HTTP/1.1 " << code << " " << status << "\r\n"
      << "Content-Type: " << ctype << "\r\n"
      << "Content-Length: " << body.size() << "\r\n"
      << "Connection: close\r\n"
      << "Cache-Control: no-store\r\n"
      << "X-Content-Type-Options: nosniff\r\n"
      << "\r\n";
    std::string head = o.str();
    send_all(s, head.data(), head.size());
    send_all(s, body.data(), body.size());
}

void send_json_error(SOCKET s, int code, const char *status, const std::string &err) {
    send_response(s, code, status, std::string("{\"error\":\"") + json_escape(err) + "\"}");
}

bool token_ok(const HeaderMap &h) {
    if (g_token.empty()) return true;
    std::string auth = h.get("authorization");
    const std::string bearer = "Bearer ";
    if (auth.size() > bearer.size() && to_lower(auth.substr(0, bearer.size())) == "bearer ") {
        std::string got = auth.substr(bearer.size());
        trim_inplace(got);
        return got == g_token;
    }
    std::string x = h.get("x-uvoice-token");
    trim_inplace(x);
    return x == g_token;
}

/* Extract the first file part from a simple multipart body. */
bool extract_multipart(const std::vector<char> &body, const std::string &ctype, std::vector<char> &out) {
    std::string cl = to_lower(ctype);
    size_t bp = cl.find("boundary=");
    if (bp == std::string::npos) return false;
    std::string boundary = ctype.substr(bp + 9);
    // original case from ctype
    size_t raw = to_lower(ctype).find("boundary=");
    boundary = ctype.substr(raw + 9);
    if (!boundary.empty() && boundary.front() == '"') {
        boundary.erase(0, 1);
        size_t q = boundary.find('"');
        if (q != std::string::npos) boundary = boundary.substr(0, q);
    }
    trim_inplace(boundary);
    if (boundary.empty() || boundary.size() > 200) return false;
    std::string mark = "--" + boundary;
    std::string data(body.begin(), body.end());
    size_t pos = data.find(mark);
    if (pos == std::string::npos) return false;
    pos += mark.size();
    if (pos + 1 < data.size() && data[pos] == '\r') pos++;
    if (pos < data.size() && data[pos] == '\n') pos++;
    // skip part headers
    size_t hdr_end = data.find("\r\n\r\n", pos);
    size_t sep_len = 4;
    if (hdr_end == std::string::npos) {
        hdr_end = data.find("\n\n", pos);
        sep_len = 2;
        if (hdr_end == std::string::npos) return false;
    }
    std::string part_headers = to_lower(data.substr(pos, hdr_end - pos));
    if (part_headers.find("content-disposition:") == std::string::npos) return false;
    size_t start = hdr_end + sep_len;
    size_t next = data.find("\r\n" + mark, start);
    if (next == std::string::npos) next = data.find("\n" + mark, start);
    if (next == std::string::npos) next = data.find(mark, start);
    if (next == std::string::npos || next < start) return false;
    out.assign(data.begin() + start, data.begin() + next);
    return !out.empty();
}

void handle_client(SOCKET s) {
    // cap time for header read
    std::string hdr;
    char ch;
    DWORD start = GetTickCount();
    bool done = false;
    while (hdr.size() < kMaxHeaderBytes) {
        if ((int)(GetTickCount() - start) > 10000) {
            send_json_error(s, 408, "Request Timeout", "timeout");
            return;
        }
        TIMEVAL tv{1, 0};
        fd_set rfds;
        FD_ZERO(&rfds);
        FD_SET(s, &rfds);
        if (select(0, &rfds, NULL, NULL, &tv) <= 0) continue;
        int r = recv(s, &ch, 1, 0);
        if (r <= 0) return;
        hdr.push_back(ch);
        if (hdr.size() >= 4 && hdr.compare(hdr.size() - 4, 4, "\r\n\r\n") == 0) {
            done = true;
            break;
        }
    }
    if (!done) {
        send_json_error(s, 431, "Request Header Fields Too Large", "headers too large");
        return;
    }

    size_t line_end = hdr.find("\r\n");
    if (line_end == std::string::npos) {
        send_json_error(s, 400, "Bad Request", "bad request line");
        return;
    }
    std::string req = hdr.substr(0, line_end);
    std::istringstream rs(req);
    std::string method, path, ver;
    rs >> method >> path >> ver;
    if (method.empty() || path.empty()) {
        send_json_error(s, 400, "Bad Request", "bad request line");
        return;
    }
    // strip query string; tokens are not accepted in the URL
    size_t qpos = path.find('?');
    if (qpos != std::string::npos) path = path.substr(0, qpos);

    HeaderMap headers;
    size_t cursor = line_end + 2;
    while (cursor + 2 <= hdr.size()) {
        size_t nl = hdr.find("\r\n", cursor);
        if (nl == std::string::npos) break;
        if (nl == cursor) break;
        std::string line = hdr.substr(cursor, nl - cursor);
        cursor = nl + 2;
        size_t col = line.find(':');
        if (col == std::string::npos) continue;
        std::string k = to_lower(line.substr(0, col));
        std::string v = line.substr(col + 1);
        trim_inplace(k);
        trim_inplace(v);
        headers.items.emplace_back(k, v);
    }

    if (method == "GET" && path == "/health") {
        if (g_ready.load()) send_response(s, 200, "OK", "{\"status\":\"ok\"}");
        else send_response(s, 503, "Service Unavailable", "{\"status\":\"loading\"}");
        return;
    }

    if (method == "POST" && path == "/transcribe") {
        if (!token_ok(headers)) {
            send_json_error(s, 401, "Unauthorized", "missing or invalid token");
            return;
        }
        if (!g_ready.load()) {
            send_json_error(s, 503, "Service Unavailable", "loading");
            return;
        }
        bool expected = false;
        if (!g_busy.compare_exchange_strong(expected, true)) {
            send_json_error(s, 429, "Too Many Requests", "busy");
            return;
        }
        struct BusyGuard { ~BusyGuard() { g_busy.store(false); } } busy_guard;

        std::string clen = headers.get("content-length");
        if (clen.empty()) {
            send_json_error(s, 411, "Length Required", "Content-Length required");
            return;
        }
        // Reject chunked bodies so a size cap cannot be bypassed.
        std::string te = to_lower(headers.get("transfer-encoding"));
        if (!te.empty() && te != "identity") {
            send_json_error(s, 400, "Bad Request", "Transfer-Encoding not supported");
            return;
        }
        unsigned long long n = std::strtoull(clen.c_str(), NULL, 10);
        if (n == 0 || n > g_max_upload) {
            send_json_error(s, 413, "Payload Too Large", "upload exceeds limit");
            return;
        }
        std::vector<char> body((size_t)n);
        if (!recv_n(s, body.data(), (size_t)n, 60000)) {
            send_json_error(s, 400, "Bad Request", "failed to read body");
            return;
        }

        std::string ctype = headers.get("content-type");
        std::vector<char> audio;
        std::string cl = to_lower(ctype);
        if (cl.find("multipart/form-data") != std::string::npos) {
            if (!extract_multipart(body, ctype, audio)) {
                send_json_error(s, 400, "Bad Request", "could not read multipart audio");
                return;
            }
        } else {
            audio.swap(body);
        }

        std::string ext = sniff_audio(audio);
        if (ext.empty()) {
            send_json_error(s, 415, "Unsupported Media Type", "only WAV and MP3 audio are accepted");
            return;
        }

        TempFile tmp;
        std::string tmpdir = join_path(g_root, "tmp");
        ensure_dir(tmpdir);
        tmp.path = join_path(tmpdir, "uvoice-" + random_hex(16) + ext);
        // Only our generated path is ever sent to the engine.
        if (!write_all_file(tmp.path, audio.data(), audio.size())) {
            send_json_error(s, 500, "Internal Server Error", "could not write temp file");
            return;
        }
        log_line("transcribe " + ext + " " + std::to_string(audio.size()) + " bytes");
        TranscribeResult tr = transcribe_file(tmp.path);
        // TempFile destructor deletes the file.
        if (!tr.ok) {
            send_json_error(s, tr.http, "Error", tr.error.empty() ? "transcribe failed" : tr.error);
            return;
        }
        std::ostringstream json;
        json.setf(std::ios::fixed);
        json.precision(4);
        json << "{\"text\":\"" << json_escape(tr.text) << "\","
             << "\"seconds\":" << tr.seconds << ","
             << "\"rtf\":" << tr.rtf << "}";
        send_response(s, 200, "OK", json.str());
        return;
    }

    if (method != "GET" && method != "POST" && method != "HEAD") {
        send_json_error(s, 405, "Method Not Allowed", "method not allowed");
        return;
    }
    send_json_error(s, 404, "Not Found", "not found");
}

BOOL WINAPI console_ctrl(DWORD) {
    g_stop.store(true);
    if (g_listen != INVALID_SOCKET) closesocket(g_listen);
    return TRUE;
}

void write_pid() {
    std::string path = join_path(g_root, "uvoice.pid");
    std::ofstream o(path, std::ios::trunc);
    o << GetCurrentProcessId() << "\n";
}

void remove_pid() {
    DeleteFileA(join_path(g_root, "uvoice.pid").c_str());
}

} // namespace

int main() {
    g_root = exe_dir();
    ensure_dir(join_path(g_root, "logs"));
    ensure_dir(join_path(g_root, "tmp"));
    g_log_path = join_path(join_path(g_root, "logs"), "uvoice.log");
    load_config();

    HANDLE inst = CreateMutexA(NULL, TRUE, "Local\\uVoice-NJLandman");
    if (!inst || GetLastError() == ERROR_ALREADY_EXISTS) {
        log_line("uVoice is already running.");
        return 1;
    }

    WSADATA wsa;
    if (WSAStartup(MAKEWORD(2, 2), &wsa) != 0) {
        log_line("WSAStartup failed.");
        return 1;
    }

    g_job = CreateJobObjectA(NULL, NULL);
    if (g_job) {
        JOBOBJECT_EXTENDED_LIMIT_INFORMATION jeli{};
        jeli.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
        SetInformationJobObject(g_job, JobObjectExtendedLimitInformation, &jeli, sizeof(jeli));
    }

    SetConsoleCtrlHandler(console_ctrl, TRUE);
    write_pid();
    log_line(std::string(kAppName) + " starting on 127.0.0.1:" + std::to_string(g_port));

    if (!spawn_engine()) {
        log_line("Failed to start the speech engine.");
        remove_pid();
        stop_engine();
        if (g_job) CloseHandle(g_job);
        WSACleanup();
        return 1;
    }
    g_ready.store(true);

    g_listen = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    if (g_listen == INVALID_SOCKET) {
        log_line("socket() failed.");
        stop_engine();
        remove_pid();
        WSACleanup();
        return 1;
    }
    BOOL yes = TRUE;
    setsockopt(g_listen, SOL_SOCKET, SO_REUSEADDR, (const char *)&yes, sizeof(yes));

    sockaddr_in addr{};
    addr.sin_family = AF_INET;
    addr.sin_port = htons(g_port);
    // Security: bind loopback only. Never 0.0.0.0 / INADDR_ANY.
    inet_pton(AF_INET, "127.0.0.1", &addr.sin_addr);

    if (bind(g_listen, (sockaddr *)&addr, sizeof(addr)) != 0) {
        log_line("bind(127.0.0.1:" + std::to_string(g_port) + ") failed, error " + std::to_string(WSAGetLastError()));
        closesocket(g_listen);
        stop_engine();
        remove_pid();
        WSACleanup();
        return 1;
    }
    if (listen(g_listen, 16) != 0) {
        log_line("listen() failed.");
        closesocket(g_listen);
        stop_engine();
        remove_pid();
        WSACleanup();
        return 1;
    }
    log_line("Listening on http://127.0.0.1:" + std::to_string(g_port));

    while (!g_stop.load()) {
        sockaddr_in peer{};
        int plen = sizeof(peer);
        SOCKET c = accept(g_listen, (sockaddr *)&peer, &plen);
        if (c == INVALID_SOCKET) {
            if (g_stop.load()) break;
            continue;
        }
        // Belt and braces: drop any peer that is not loopback.
        char ip[INET_ADDRSTRLEN] = {0};
        inet_ntop(AF_INET, &peer.sin_addr, ip, sizeof(ip));
        if (std::strcmp(ip, "127.0.0.1") != 0) {
            log_line(std::string("rejected non-localhost peer ") + ip);
            closesocket(c);
            continue;
        }
        std::thread([c]() {
            handle_client(c);
            closesocket(c);
        }).detach();
    }

    log_line("Shutting down.");
    stop_engine();
    if (g_listen != INVALID_SOCKET) closesocket(g_listen);
    if (g_job) CloseHandle(g_job);
    remove_pid();
    WSACleanup();
    return 0;
}
