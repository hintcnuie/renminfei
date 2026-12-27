 // ============================================================
//  中国人民飞  —  终端里的飞行小游戏（纯 C++，无第三方库）
//
//  ↑ 上升    ↓ 下降    ← 左转    → 右转    = 退出
//  从地面起飞，一路爬到 136 米就算抵达终点。
// ============================================================

#include <algorithm>
#include <chrono>
#include <cmath>
#include <csignal>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <random>
#include <string>
#include <thread>
#include <vector>

#include <termios.h>
#include <unistd.h>
#include <sys/ioctl.h>
#include <sys/select.h>

using namespace std;

// ----------------------------- 基础参数 -----------------------------
static const double GOAL_ALT = 1000.0;       // 终点高度：1000 米（1 千米）
static const double METERS_PER_ROW = 2.0;    // 屏幕一行 = 2 米
static const double CLIMB_BASE = 30.0;       // 自然爬升速度 m/s
static const double CLIMB_UP = 30.0;         // 按 ↑ 的爬升速度
static const double CLIMB_DOWN = -30.0;      // 按 ↓ 的下滑速度
static const double SIDE_SPEED = 26.0;       // 左右速度（字符/秒）

enum CellColor { C_NONE = 0, C_CLOUD, C_BIRD, C_BALLOON, C_PLAYER, C_GOAL, C_GROUND };

struct Hazard {
    double x = 0;      // 列
    double alt = 0;    // 高度（米）
    double vx = 0;     // 横向速度（字符/秒）
    int type = 0;      // 0=云 1=小鸟 2=热气球
};

struct Game {
    double alt = 0.0;   // 当前高度（米）
    double x = 30.0;    // 横向位置（列）
    double vy = 0.0;
    double vx = 0.0;
    double invuln = 0.0;   // 撞击后的无敌时间
    double spawnT = 0.0;
    double cloudT = 0.0;
    double msgT = 0.0;
    double elapsed = 0.0;
    bool won = false;
    int W = 76, H = 19;
    vector<Hazard> hz;
    string msg;
    int hits = 0;
    mt19937 rng{20261212u};

    double rnd(double a, double b) {
        return a + (b - a) * (double)(rng() % 10000) / 10000.0;
    }
};

struct Keys {
    bool up = false, down = false, left = false, right = false;
    bool quit = false, any = false;
};

// ----------------------------- 终端控制 -----------------------------
static termios g_orig;
static bool g_raw = false;

static void termRestore() {
    if (!g_raw) return;
    tcsetattr(STDIN_FILENO, TCSAFLUSH, &g_orig);
    g_raw = false;
    fputs("\x1b[0m\x1b[?25h\x1b[?1049l", stdout);
    fflush(stdout);
}

static void onSignal(int) {
    termRestore();
    _exit(0);
}

static bool termInit() {
    if (!isatty(STDIN_FILENO)) return false;
    if (tcgetattr(STDIN_FILENO, &g_orig) != 0) return false;
    termios raw = g_orig;
    raw.c_lflag &= ~(ICANON | ECHO);
    raw.c_iflag &= ~(IXON | ICRNL);
    raw.c_oflag &= ~ONLCR;   // 自己处理 \r\n
    raw.c_cc[VMIN] = 0;
    raw.c_cc[VTIME] = 0;
    if (tcsetattr(STDIN_FILENO, TCSAFLUSH, &raw) != 0) return false;
    g_raw = true;
    signal(SIGINT, onSignal);
    signal(SIGTERM, onSignal);
    fputs("\x1b[?1049h\x1b[?25l\x1b[2J\x1b[H", stdout);
    fflush(stdout);
    return true;
}

static void termSize(int &cols, int &rows) {
    struct winsize ws;
    cols = 80; rows = 24;
    if (ioctl(STDOUT_FILENO, TIOCGWINSZ, &ws) == 0 && ws.ws_col > 0 && ws.ws_row > 0) {
        cols = ws.ws_col;
        rows = ws.ws_row;
    }
}

// 读键：方向键是 ESC [ A/B/C/D（部分终端为 ESC O A/B/C/D）
static void readKeys(Keys &k) {
    unsigned char buf[128];
    int n = (int)read(STDIN_FILENO, buf, sizeof(buf));
    if (n <= 0) return;
    k.any = true;
    for (int i = 0; i < n; ++i) {
        unsigned char c = buf[i];
        if (c == 27) {
            if (i + 2 < n && (buf[i + 1] == '[' || buf[i + 1] == 'O')) {
                unsigned char d = buf[i + 2];
                if (d == 'A') k.up = true;
                else if (d == 'B') k.down = true;
                else if (d == 'C') k.right = true;
                else if (d == 'D') k.left = true;
                i += 2;
            }
        } else if (c == '=') {
            k.quit = true;
        } else if (c == 'q' || c == 'Q') {
            k.quit = true;
        }
    }
}

// ----------------------------- 游戏逻辑 -----------------------------
static void update(Game &g, const Keys &k, double dt) {
    g.elapsed += dt;
    if (g.invuln > 0) g.invuln -= dt;
    if (g.msgT > 0) { g.msgT -= dt; if (g.msgT <= 0) g.msg.clear(); }

    // 垂直：默认缓慢爬升，↑ 加速上升，↓ 向下滑
    double tvy = CLIMB_BASE;
    if (k.up) tvy = CLIMB_UP;
    else if (k.down) tvy = CLIMB_DOWN;
    g.vy += (tvy - g.vy) * min(1.0, dt * 7.0);

    // 水平：← 往左拐，→ 往右拐
    double dir = (k.right ? 1.0 : 0.0) - (k.left ? 1.0 : 0.0);
    g.vx += (dir * SIDE_SPEED - g.vx) * min(1.0, dt * 9.0);

    g.alt += g.vy * dt;
    g.x += g.vx * dt;

    if (g.alt < 0.0) { g.alt = 0.0; if (g.vy < 0) g.vy = 0; }
    double lo = 1.6, hi = g.W - 2.6;
    if (g.x < lo) { g.x = lo; if (g.vx < 0) g.vx = 0; }
    if (g.x > hi) { g.x = hi; if (g.vx > 0) g.vx = 0; }

    // 云（纯装饰）
    g.cloudT -= dt;
    if (g.cloudT <= 0) {
        g.cloudT = g.rnd(0.45, 1.4);
        Hazard h;
        h.type = 0;
        h.x = g.rnd(3, g.W - 4);
        h.alt = g.alt + g.rnd(2, 34);
        h.vx = g.rnd(-2.5, 2.5);
        g.hz.push_back(h);
    }

    // 小鸟 / 热气球（会撞人）
    g.spawnT -= dt;
    if (g.spawnT <= 0) {
        double diff = min(1.0, g.alt / 90.0);          // 越高越密
        g.spawnT = g.rnd(0.75, 1.45) * (1.0 - 0.30 * diff);
        Hazard h;
        h.type = (g.rng() % 2) ? 1 : 2;
        h.x = g.rnd(3, g.W - 4);
        h.alt = g.alt + g.rnd(8, 32);
        double sp = g.rnd(3.0, 9.0) * (1.0 + 0.35 * diff);
        h.vx = (g.rng() % 2 ? 1.0 : -1.0) * sp;
        int live = 0;
        for (const auto &o : g.hz) if (o.type != 0) ++live;
        if (live < 10) g.hz.push_back(h);
    }

    // 移动 + 边界反弹
    for (auto &h : g.hz) {
        h.x += h.vx * dt;
        if (h.x < 2.0) { h.x = 2.0; h.vx = fabs(h.vx); }
        if (h.x > g.W - 3.0) { h.x = g.W - 3.0; h.vx = -fabs(h.vx); }
    }

    // 碰撞
    for (size_t i = 0; i < g.hz.size(); ) {
        Hazard &h = g.hz[i];
        bool hit = false;
        if (h.type != 0 && g.invuln <= 0.0 &&
            fabs(h.x - g.x) < 2.0 && fabs(h.alt - g.alt) < 3.0) {
            hit = true;
            double pen = (h.type == 1) ? 5.0 : 3.0;
            g.alt = max(0.0, g.alt - pen);
            g.invuln = 1.4;
            g.hits++;
            g.msg = (h.type == 1) ? "撞到小鸟了！高度 -5 米"
                                  : "撞上热气球！高度 -3 米";
            g.msgT = 1.6;
        }
        // 落在镜头下方太远的对象删掉
        if (h.alt < g.alt - 90.0) hit = true;
        if (hit) g.hz.erase(g.hz.begin() + i);
        else ++i;
    }

    if (g.alt >= GOAL_ALT) { g.alt = GOAL_ALT; g.won = true; }
}

// ----------------------------- 渲染 -----------------------------
static const char *cellColor(unsigned char c) {
    switch (c) {
        case C_CLOUD:   return "\x1b[38;5;246m";
        case C_BIRD:    return "\x1b[1;38;5;203m";
        case C_BALLOON: return "\x1b[1;38;5;214m";
        case C_PLAYER:  return "\x1b[1;38;5;226m";
        case C_GOAL:    return "\x1b[1;38;5;51m";
        case C_GROUND:  return "\x1b[38;5;35m";
        default:        return "\x1b[0m";
    }
}

static void buildFrame(const Game &g, bool won, vector<string> &play,
                       vector<vector<unsigned char>> &pc, vector<string> &hud) {
    const int W = g.W, H = g.H;
    play.assign(H, string(W, ' '));
    pc.assign(H, vector<unsigned char>(W, C_NONE));

    double camBottom = g.alt - 0.42 * H * METERS_PER_ROW;
    if (camBottom < -METERS_PER_ROW) camBottom = -METERS_PER_ROW;

    auto rowOf = [&](double a) -> int {
        double r = (double)(H - 1) - (a - camBottom) / METERS_PER_ROW;
        long rr = lround(r);
        if (rr < 0 || rr >= H) return -1;
        return (int)rr;
    };
    auto put = [&](int r, int c, char ch, unsigned char col) {
        if (r < 0 || r >= H || c < 0 || c >= W) return;
        play[r][c] = ch;
        pc[r][c] = col;
    };

    // 地面
    int gr = rowOf(0.0);
    if (gr >= 0)
        for (int c = 0; c < W; ++c) put(gr, c, '_', C_GROUND);

    // 136 米终点线
    int gol = rowOf(GOAL_ALT);
    bool gol_row_visible = (gol >= 0) && (GOAL_ALT > g.alt);
    if (gol >= 0) {
        for (int c = 0; c < W; ++c) put(gol, c, (c % 2 == 0) ? '-' : '=', C_GOAL);
    }

    // 云与障碍
    for (const auto &h : g.hz) {
        int r = rowOf(h.alt);
        int cx = (int)lround(h.x);
        if (r < 0) continue;
        if (h.type == 0) {
            put(r, cx - 1, '~', C_CLOUD);
            put(r, cx,     '~', C_CLOUD);
            put(r, cx + 1, '~', C_CLOUD);
        } else if (h.type == 1) {
            put(r, cx, 'v', C_BIRD);
        } else {
            put(r, cx, 'O', C_BALLOON);
            put(r, cx, 'O', C_BALLOON);
        }
    }

    // 玩家：三行小人
    int pr = rowOf(g.alt);
    int px = (int)lround(g.x);
    bool blink = (!won) && g.invuln > 0.0 && (((int)(g.invuln * 12)) % 2 == 0);
    if (!blink) {
        unsigned char col = C_PLAYER;
        put(pr - 1, px, 'o', col);
        put(pr, px - 1, '/', col);
        put(pr, px,     '|', col);
        put(pr, px + 1, '\\', col);
        put(pr + 1, px - 1, '/', col);
        put(pr + 1, px + 1, '\\', col);
    }

    // ---------------- HUD ----------------
    char line[512];
    int barW = min(30, max(16, W - 46));
    double prog = g.alt / GOAL_ALT;
    int filled = (int)lround(prog * barW);
    filled = max(0, min(barW, filled));
    string bar = "[";
    for (int i = 0; i < barW; ++i) bar += (i < filled ? '#' : '.');
    bar += "]";
    snprintf(line, sizeof(line), " 高度 %5.1f / %.0f 米  %s %3d%%  ",
             g.alt, GOAL_ALT, bar.c_str(), (int)lround(prog * 100));
    hud.push_back(line);

    snprintf(line, sizeof(line), " 用时 %.1f 秒   撞击 %d 次   %s",
             g.elapsed, g.hits,
             g.alt >= GOAL_ALT ? "抵达终点！" : (g.alt > 100 ? "快到了" : "继续爬升"));
    hud.push_back(line);

    if (won) {
        hud.push_back(" ★ 抵达 136 米，中国人民飞！ ★   按任意键退出");
    } else {
        hud.push_back(" ↑ 上升   ↓ 下降   ← 左拐   → 右拐   = 退出");
        if (!g.msg.empty()) hud.push_back(" " + g.msg);
        else if (gol_row_visible)
            hud.push_back(" ★ 终点线（136 米）已进入视野，冲上去！");
        else hud.push_back(" ");
    }
}

static string emitAnsi(const vector<string> &play, const vector<vector<unsigned char>> &pc,
                       const vector<string> &hud, int W) {
    string out;
    out.reserve((size_t)W * (play.size() + hud.size()) * 2 + 1024);
    out += "\x1b[H";
    for (size_t r = 0; r < play.size(); ++r) {
        unsigned char cur = 255;
        for (int c = 0; c < W; ++c) {
            unsigned char col = pc[r][c];
            if (col != cur) { out += cellColor(col); cur = col; }
            out += play[r][c];
        }
        out += "\x1b[0m\x1b[K\r\n";
    }
    for (const auto &s : hud) { out += s; out += "\x1b[K\r\n"; }
    return out;
}

// ----------- 无界面模式：跑一段固定脚本，输出一帧纯文本（用于自检/截图）-----------
static int runFrameMode(double seconds, int W, int H, bool showHud) {
    Game g;
    g.W = W; g.H = H; g.x = W * 0.35;
    const double dt = 1.0 / 60.0;
    int steps = (int)(seconds / dt);
    for (int i = 0; i < steps; ++i) {
        Keys k;
        double t = i * dt;
        k.up = true;                       // 一直按住 ↑
        k.left = ((int)(t / 1.6) % 2 == 0);
        k.right = !k.left;
        update(g, k, dt);
    }
    vector<string> play, hud;
    vector<vector<unsigned char>> pc;
    buildFrame(g, g.won, play, pc, hud);
    string out;
    for (auto &row : play) {
        size_t e = row.find_last_not_of(' ');
        string s = (e == string::npos) ? string() : row.substr(0, e + 1);
        out += s + "\n";
    }
    if (showHud) for (auto &s : hud) out += s + "\n";
    fputs(out.c_str(), stdout);
    return 0;
}

// ----------- 把一帧渲染成 SVG 图片（用于截图/分享，可选功能）-----------
static const char *cellHex(unsigned char c) {
    switch (c) {
        case C_CLOUD:   return "#8d99a6";
        case C_BIRD:    return "#ff6161";
        case C_BALLOON: return "#ffb03a";
        case C_PLAYER:  return "#ffe14d";
        case C_GOAL:    return "#3fd7ff";
        case C_GROUND:  return "#4ec06a";
        default:        return "#cfd8e2";
    }
}

static void writeSvg(const string &path, double seconds) {
    Game g;
    g.W = 76; g.H = 19; g.x = g.W * 0.35;
    const double dt = 1.0 / 60.0;
    int steps = (int)(seconds / dt);
    for (int i = 0; i < steps; ++i) {
        Keys k;
        double t = i * dt;
        k.up = true;
        k.left = ((int)(t / 1.6) % 2 == 0);
        k.right = !k.left;
        update(g, k, dt);
    }
    vector<string> play, hud;
    vector<vector<unsigned char>> pc;
    buildFrame(g, g.won, play, pc, hud);

    const int cellW = 15, lineH = 31, padX = 32, padY = 26, titleH = 44;
    int Wp = g.W, Hp = g.H;
    int winW = Wp * cellW + padX * 2;
    int winH = titleH + padY + Hp * lineH + 18 + (int)hud.size() * lineH + padY;
    const int margin = 26;
    int S = max(winW, winH) + margin * 2;       // 正方形画布，缩略图/分享不会被裁切
    int wx = (S - winW) / 2, wy = (S - winH) / 2;

    FILE *f = fopen(path.c_str(), "w");
    if (!f) { fprintf(stderr, "无法写入 %s\n", path.c_str()); return; }

    fprintf(f, "<svg xmlns='http://www.w3.org/2000/svg' width='%d' height='%d' viewBox='0 0 %d %d'>",
            S, S, S, S);
    fprintf(f, "<defs>"
               "<linearGradient id='sky' x1='0' y1='0' x2='0' y2='1'>"
               "<stop offset='0' stop-color='#0a1018'/><stop offset='1' stop-color='#101a26'/>"
               "</linearGradient>"
               "<clipPath id='win'><rect x='%d' y='%d' width='%d' height='%d' rx='14'/></clipPath>"
               "</defs>", wx, wy, winW, winH);
    fprintf(f, "<rect width='%d' height='%d' fill='#05070a'/>", S, S);
    fprintf(f, "<rect x='%d' y='%d' width='%d' height='%d' rx='14' fill='#0b0e13' "
               "stroke='#242b36' stroke-width='2'/>", wx - 1, wy - 1, winW + 2, winH + 2);
    fprintf(f, "<g clip-path='url(#win)'>");
    fprintf(f, "<rect x='%d' y='%d' width='%d' height='%d' fill='url(#sky)'/>",
            wx, wy, winW, winH);
    fprintf(f, "<rect x='%d' y='%d' width='%d' height='%d' fill='#171c24'/>",
            wx, wy, winW, titleH);

    const char *dots[3] = {"#ff5f57", "#febc2e", "#28c840"};
    for (int i = 0; i < 3; ++i)
        fprintf(f, "<circle cx='%d' cy='%d' r='6.5' fill='%s'/>", wx + 24 + i * 19, wy + titleH / 2, dots[i]);
    fprintf(f, "<text x='%d' y='%d' font-family='Menlo, PingFang SC, Hiragino Sans GB, monospace' "
               "font-size='16' fill='#7d8794' text-anchor='middle'>中国人民飞 — 目标 136 米</text>",
            wx + winW / 2, wy + titleH / 2 + 6);
    fprintf(f, "<line x1='%d' y1='%d' x2='%d' y2='%d' stroke='#222833' stroke-width='1'/>",
            wx, wy + titleH, wx + winW, wy + titleH);

    // 画面主体：按颜色分段输出，逐字符定位保证对齐
    for (int r = 0; r < Hp; ++r) {
        int y = wy + titleH + padY + (r + 1) * lineH - 9;
        int c = 0;
        while (c < Wp) {
            if (play[r][c] == ' ') { ++c; continue; }
            unsigned char col = pc[r][c];
            string run;
            int start = c;
            while (c < Wp && play[r][c] != ' ' && pc[r][c] == col) { run += play[r][c]; ++c; }
            fprintf(f, "<text x='%d' y='%d' xml:space='preserve' "
                       "font-family='Menlo, PingFang SC, Hiragino Sans GB, monospace' "
                       "font-size='23' fill='%s'>%s</text>",
                    wx + padX + start * cellW, y, cellHex(col), run.c_str());
        }
    }

    // HUD
    int y0 = wy + titleH + padY + Hp * lineH + 18;
    for (size_t i = 0; i < hud.size(); ++i) {
        const char *fill = (hud[i].find("★") != string::npos) ? "#ffe14d" : "#bcc6d2";
        fprintf(f, "<text x='%d' y='%d' xml:space='preserve' "
                   "font-family='Menlo, PingFang SC, Hiragino Sans GB, monospace' "
                   "font-size='20' fill='%s'>%s</text>",
                wx + padX, y0 + (int)(i + 1) * lineH - 9, fill, hud[i].c_str());
    }
    fprintf(f, "</g></svg>");
    fclose(f);
    printf("已生成 %s（高度 %.1f 米）\n", path.c_str(), g.alt);
}

// ----------------------------- 主循环 -----------------------------
int main(int argc, char **argv) {
    bool frameMode = false, showHud = true;
    double frameSec = 14.0;
    for (int i = 1; i < argc; ++i) {
        string a = argv[i];
        if (a == "--frame") { frameMode = true; if (i + 1 < argc) frameSec = atof(argv[++i]); }
        else if (a == "--svg") { if (i + 2 < argc) { writeSvg(argv[i + 1], atof(argv[i + 2])); return 0; } }
        else if (a == "--no-hud") showHud = false;
        else if (a == "-h" || a == "--help") {
            printf("中国人民飞 —— 终端飞行小游戏\n\n"
                   "  ↑ 上升    ↓ 下降    ← 左拐    → 右拐    = 退出\n"
                   "  从地面起飞，飞到 136 米即抵达终点。\n\n"
                   "  参数：\n"
                   "    --frame [秒]   无界面跑一段脚本并输出一帧纯文本（自检用）\n"
                   "    --svg <文件> <秒>  把某一帧渲染成 SVG 图片（截图用）\n"
                   "    -h, --help     显示本帮助\n");
            return 0;
        }
    }
    if (frameMode) return runFrameMode(frameSec, 76, 19, showHud);

    int cols = 80, rows = 24;
    termSize(cols, rows);
    Game g;
    g.W = max(40, min(cols - 1, 96));
    g.H = max(12, min(rows - 5, 26));
    g.x = g.W * 0.35;

    if (!termInit()) {
        fprintf(stderr, "请在真实终端里运行本程序（需要 tty）。\n");
        return 1;
    }

    using clock = chrono::steady_clock;
    auto t0 = clock::now();
    double lastT = 0.0;   // 上一帧开始时刻（用于算 dt，保证物理时间与真实时间一致）
    string buf;

    while (true) {
        double t = chrono::duration<double>(clock::now() - t0).count();
        double dt = t - lastT;
        lastT = t;
        if (dt < 0.0) dt = 0.0;
        if (dt > 0.10) dt = 0.10;   // 掉帧/挂起时不让一帧跳过太多

        Keys k;
        readKeys(k);
        if (k.quit) break;

        if (g.won) {
            if (k.any) break;
        } else {
            update(g, k, dt);
        }

        vector<string> play, hud;
        vector<vector<unsigned char>> pc;
        buildFrame(g, g.won, play, pc, hud);
        buf = emitAnsi(play, pc, hud, g.W);
        fputs(buf.c_str(), stdout);
        fflush(stdout);

        // 保持约 60 帧/秒
        double frameEnd = chrono::duration<double>(clock::now() - t0).count();
        double wait = 1.0 / 60.0 - (frameEnd - t);
        if (wait > 0.0) this_thread::sleep_for(chrono::duration<double>(wait));
    }

    termRestore();
    if (g.won) {
        printf("抵达 136 米！用时 %.1f 秒，撞击 %d 次。\n中国人民飞！\n", g.elapsed, g.hits);
    } else {
        printf("已退出（高度 %.1f 米 / 136 米）。\n", g.alt);
    }
    return 0;
}