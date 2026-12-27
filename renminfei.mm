// ============================================================
//  C++创作中国人民飞  ——  原生窗口版（Cocoa + CoreGraphics）
//
//  ↑ 上升    ↓ 下降    ← 左拐    → 右拐
//  D 格挡    = 退出    O 重新开始
//  一路躲开小鸟、热气球和白鸽，飞到 1000 米（1 千米）抵达终点。
//  白鸽会低头蓄力后用头槌冲撞过来；举盾（D）可以把它挡碎。
//  碰到普通障碍物立即死亡（不是扣高度）。
//
//  编译：clang++ -std=c++11 -O2 -fobjc-arc -framework Cocoa -framework ImageIO
//                 -o renminfei renminfei.mm
// ============================================================

#import <Cocoa/Cocoa.h>
#import <ImageIO/ImageIO.h>
#import <AVFoundation/AVFoundation.h>

#include <algorithm>
#include <chrono>
#include <cmath>
#include <random>
#include <string>
#include <vector>

using namespace std;

// ----------------------------- 常量 -----------------------------
static const float GOAL_M      = 1000.0f;  // 终点高度（米）= 1 千米
static const float WINDOW_M    = 26.0f;    // 视野高度（米）
// 小人速度：30 米/秒（m/s）
static const float SPEED_MS    = 30.0f;    // 小人速度，单位：米/秒
static const float CLIMB_BASE  = SPEED_MS;   // 不按键时的自然爬升 m/s
static const float CLIMB_UP    = SPEED_MS;   // 按住 ↑
static const float CLIMB_DOWN = -SPEED_MS;   // 按住 ↓
static const float SIDE_SPEED  = SPEED_MS;   // 左右速度 m/s

static const CGFloat C_W   = 780;          // 窗口逻辑宽（点）
static const CGFloat C_H   = 720;          // 窗口逻辑高（点）
static const CGFloat C_HUD = 104;          // 底部信息栏高度
static const float   PT_M  = (float)((C_H - C_HUD) / WINDOW_M);   // 每米多少点

// ----------------------------- 游戏数据（纯 C++）-----------------------------
struct Input { bool up = false, down = false, left = false, right = false, block = false; };

struct Obstacle { float x = 0, alt = 0, vx = 0, va = 0, r = 0.5f, phase = 0; int type = 0; // 0=小鸟 1=热气球 2=白鸽
                  bool spitter = false; float spitT = 0;
                  bool hasRock = false; float holdT = 0;      // 嘴里/手里正叼着石头
                  int gstate = 0; float chargeT = 0; };       // 白鸽：飘着/发现你/头槌冲撞的计时
static const int GS_DRIFT = 0, GS_NOTICE = 1, GS_RUSH = 2;   // 白鸽：飘着 / 发现你 / 头槌冲撞中
struct Rock     { float x = 0, alt = 0, vx = 0, va = 0, r = 0.28f, rot = 0, spin = 0; };
struct Cloud    { float x = 0, alt = 0, r = 1.5f, a = 0.2f, vx = 0; };
struct Particle { float x = 0, alt = 0, vx = 0, va = 0, life = 0, maxLife = 1, size = 2;
                  float cr = 1, cg = 1, cb = 1; };

// 拖入 / 打开的文件（文件名、路径、正文行、字节数；size=-1 表示还没载入）
static std::string g_fileName, g_filePath, g_fileText;
static std::vector<std::string> g_fileLines;
static long long g_fileSize = -1;
static const int kFileMaxLines = 14;   // 面板里最多显示多少行正文
static bool g_panelOpen = true;       // 文件面板是否展开（收起后只剩小标签）
static CGRect g_panelCloseRect = CGRectZero;  // ✕ 按钮热区
static CGRect g_panelPillRect  = CGRectZero;  // 收起后小标签热区

// 最佳成绩记录：只有通关（飞到 1000 米）才写盘；中途撞死不记录。
// 自检 / 截图模式下 g_recordPersist=false，不污染真实记录。
static bool g_recordPersist = true;
static NSString *const kBestKey = @"renminfei.bestSeconds";
static float loadBestRecord() {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    if (![ud objectForKey:kBestKey]) return -1;
    return [ud floatForKey:kBestKey];
}
static void saveBestRecord(float t) {
    if (!g_recordPersist) return;
    [[NSUserDefaults standardUserDefaults] setFloat:t forKey:kBestKey];
}

// ----------------------------- 音效（代码合成 PCM，无外部音频文件） -----------------------------
// 飞行：循环风声“呲呲”；撞死：三连低音“嘟嘟嘟”；通关：上行琶音“耶”。
static bool g_audioOn = true;
static AVAudioPlayer *g_windPlayer = nil;
static AVAudioPlayer *g_deathPlayer = nil;
static AVAudioPlayer *g_winPlayer  = nil;

static NSData *rfMakeWav(const std::vector<float> &mono, int sr) {
    int n = (int)mono.size();
    int dataLen = n * 2;
    NSMutableData *d = [NSMutableData dataWithLength:44 + dataLen];
    uint8_t *b = (uint8_t *)d.mutableBytes;
    memcpy(b, "RIFF", 4);
    uint32_t chunk = 36 + dataLen; memcpy(b + 4, &chunk, 4);
    memcpy(b + 8, "WAVE", 4);
    memcpy(b + 12, "fmt ", 4);
    uint32_t fmtSize = 16; memcpy(b + 16, &fmtSize, 4);
    uint16_t fmt = 1; memcpy(b + 20, &fmt, 2);
    uint16_t chans = 1; memcpy(b + 22, &chans, 2);
    uint32_t rate = (uint32_t)sr; memcpy(b + 24, &rate, 4);
    uint32_t byteRate = (uint32_t)(sr * 2); memcpy(b + 28, &byteRate, 4);
    uint16_t align = 2; memcpy(b + 32, &align, 2);
    uint16_t bits = 16; memcpy(b + 34, &bits, 2);
    memcpy(b + 36, "data", 4);
    memcpy(b + 40, &dataLen, 4);
    int16_t *s = (int16_t *)(b + 44);
    for (int i = 0; i < n; ++i) {
        float v = max(-1.0f, min(1.0f, mono[i]));
        s[i] = (int16_t)lroundf(v * 32767.0f);
    }
    return d;
}

static std::vector<float> rfWindSamples() {
    int sr = 22050, n = sr * 2;
    std::vector<float> v(n, 0);
    std::mt19937 r(12345);
    std::uniform_real_distribution<float> uni(-1.0f, 1.0f);
    float lp = 0;
    for (int i = 0; i < n; ++i) {
        float w = uni(r);
        lp = lp * 0.92f + w * 0.08f;                 // 低通成柔和风声
        float wob = 0.6f + 0.4f * sinf(2.0f * 3.14159265f * 1.2f * i / sr);
        v[i] = lp * 0.9f * wob;
    }
    return v;
}

static std::vector<float> rfDeathSamples() {
    int sr = 22050;
    std::vector<float> v((int)(sr * 0.7f), 0);
    for (int k = 0; k < 3; ++k) {                    // 嘟嘟嘟：三连低音
        int t0 = (int)(k * 0.24f * sr);
        int len = (int)(0.16f * sr);
        float f0 = 170.0f - 20.0f * k;
        for (int i = 0; i < len && t0 + i < (int)v.size(); ++i) {
            float ph = 2.0f * 3.14159265f * f0 * (t0 + i) / sr;
            float sq = sinf(ph) >= 0 ? 0.7f : -0.7f;
            float env = sinf(3.14159265f * i / len);
            v[t0 + i] = sq * env * 0.8f;
        }
    }
    return v;
}

static std::vector<float> rfWinSamples() {
    int sr = 22050;
    int notes[4] = { 523, 659, 784, 1047 };          // C5 E5 G5 C6 上行琶音
    std::vector<float> v;
    for (int k = 0; k < 4; ++k) {
        int len = (int)(sr * 0.18f);
        for (int i = 0; i < len; ++i) {
            float ph = 2.0f * 3.14159265f * notes[k] * i / sr;
            float tri = asinf(sinf(ph)) * 2.0f / 3.14159265f;
            float env = sinf(3.14159265f * i / len);
            v.push_back(tri * env * 0.7f);
        }
    }
    return v;
}

static void audioEnsure() {
    if (!g_audioOn) return;
    static bool inited = false;
    if (inited) return;
    inited = true;
    NSError *err = nil;
    g_windPlayer  = [[AVAudioPlayer alloc] initWithData:rfMakeWav(rfWindSamples(), 22050) error:&err];
    g_deathPlayer = [[AVAudioPlayer alloc] initWithData:rfMakeWav(rfDeathSamples(), 22050) error:&err];
    g_winPlayer   = [[AVAudioPlayer alloc] initWithData:rfMakeWav(rfWinSamples(), 22050) error:&err];
    g_windPlayer.numberOfLoops = -1;
    [g_windPlayer prepareToPlay];
    [g_deathPlayer prepareToPlay];
    [g_winPlayer prepareToPlay];
}

static void audioWindStart() { if (!g_audioOn) return; audioEnsure(); [g_windPlayer play]; }
static void audioWindStop()  { if (g_windPlayer) [g_windPlayer stop]; }
static void audioDeath()     { if (!g_audioOn) return; audioEnsure(); audioWindStop(); [g_deathPlayer play]; }
static void audioWin()       { if (!g_audioOn) return; audioEnsure(); audioWindStop(); [g_winPlayer play]; }

enum GState { GS_PLAY, GS_DEAD, GS_WIN };

struct Game {
    float alt = 0, x = 16.0f, vx = 0, vy = 0;
    float camBottom = -3.0f;
    float elapsed = 0, shake = 0, deathT = 0, ring = 0, hitX = 0, hitAlt = 0;
    float spawnT = 1.2f, cloudT = 0;
    float shieldE = 1.0f, shieldIdle = 0, shieldPop = 0, blockFlash = 0;
    bool  shieldOn = false;
    float best = -1;
    bool  newBest = false;     // 这一局通关是否刷新了最佳纪录
    int geeseKilled = 0, geeseSeen = 0, deathByGoose = 0;  // 白鸽：撞碎数 / 出现数 / 被撞死
    GState state = GS_PLAY;
    vector<Obstacle> obs;
    vector<Rock> rocks;
    vector<Cloud> clouds;
    vector<Particle> parts;
    mt19937 rng;

    Game() {
        const char *sf = getenv("RF_SEED");            // 设了 RF_SEED 就固定随机种子，方便复现同一局
        rng.seed(sf ? (unsigned)atoi(sf)
                    : (unsigned)chrono::steady_clock::now().time_since_epoch().count());
        best = loadBestRecord();                       // 读出上一次通关留下的最佳纪录
    }
    float rnd(float a, float b) { return a + (b - a) * (float)(rng() % 100000) / 100000.0f; }
    int   ri(int n) { return (int)(rng() % (unsigned)n); }
};

static float worldWidth() { return (float)C_W / PT_M; }

static void resetRun(Game &g) {
    float best = g.best;
    g = Game();
    g.best = best;
    g.x = worldWidth() * 0.5f;
    audioWindStart();                             // 新一局：风声继续
}

// ----------------------------- 逻辑 -----------------------------
static void boom(Game &g, float cr, float cg, float cb, int n, float power) {
    for (int i = 0; i < n; ++i) {
        Particle p;
        float a = g.rnd(0, 6.2831853f), sp = g.rnd(1.0f, 5.5f) * power;
        p.x = g.x; p.alt = g.alt;
        p.vx = cosf(a) * sp;
        p.va = sinf(a) * sp;
        p.maxLife = p.life = g.rnd(0.45f, 1.0f);
        p.size = g.rnd(2.5f, 7.0f);
        p.cr = cr; p.cg = cg; p.cb = cb;
        g.parts.push_back(p);
    }
}

static void die(Game &g) {
    if (g.state != GS_PLAY) return;
    g.state = GS_DEAD;
    g.deathT = 0;
    audioDeath();                                   // 撞死：嘟嘟嘟
    g.shake = 1.0f;
    g.ring = 1.0f;
    g.hitX = g.x; g.hitAlt = g.alt;
    boom(g, 1.0f, 0.55f, 0.25f, 40, 1.25f);
    boom(g, 1.0f, 0.92f, 0.55f, 22, 0.85f);
    boom(g, 1.0f, 1.0f, 1.0f, 10, 0.45f);
}

static void update(Game &g, const Input &in, float dt) {
    if (dt > 0.08f) dt = 0.08f;

    // 粒子永远更新（死亡后爆炸还要演完）
    for (size_t i = 0; i < g.parts.size();) {
        Particle &p = g.parts[i];
        p.life -= dt;
        p.alt += p.va * dt;
        p.x += p.vx * dt;
        p.va -= 5.0f * dt;          // 一点重力，落得自然
        p.vx *= (1.0f - 1.2f * dt);
        if (p.life <= 0) g.parts.erase(g.parts.begin() + i);
        else ++i;
    }
    if (g.shake > 0) g.shake = max(0.0f, g.shake - dt * 2.6f);

    if (g.state == GS_DEAD) { g.deathT += dt; return; }
    if (g.state == GS_WIN)  { g.deathT += dt; return; }
    if (g.ring > 0) g.ring = max(0.0f, g.ring - dt * 2.2f);

    g.elapsed += dt;

    // 垂直（小人速度固定为 30 米/秒，不随高度放大）
    float tvy = CLIMB_BASE;
    if (in.up) tvy = CLIMB_UP;
    else if (in.down) tvy = CLIMB_DOWN;
    g.vy += (tvy - g.vy) * min(1.0f, dt * 7.5f);

    // 横向
    float dir = (in.right ? 1.0f : 0.0f) - (in.left ? 1.0f : 0.0f);
    g.vx += (dir * SIDE_SPEED - g.vx) * min(1.0f, dt * 10.0f);

    g.alt += g.vy * dt;
    g.x += g.vx * dt;

    float lo = 0.9f, hi = worldWidth() - 0.9f;
    if (g.alt < 0) { g.alt = 0; if (g.vy < 0) g.vy = 0; }
    if (g.x < lo) { g.x = lo; if (g.vx < 0) g.vx = 0; }
    if (g.x > hi) { g.x = hi; if (g.vx > 0) g.vx = 0; }

    // 相机跟随（平滑）
    float camTarget = g.alt - WINDOW_M * 0.45f;
    if (camTarget < -WINDOW_M * 0.22f) camTarget = -WINDOW_M * 0.22f;
    g.camBottom += (camTarget - g.camBottom) * min(1.0f, dt * 7.0f);

    // 云
    g.cloudT -= dt;
    if (g.cloudT <= 0) {
        g.cloudT = g.rnd(0.55f, 1.05f);
        Cloud cl;
        cl.x = g.rnd(-2.0f, worldWidth() + 2.0f);
        cl.alt = g.camBottom + WINDOW_M * g.rnd(0.9f, 1.6f);
        cl.r = g.rnd(0.9f, 2.4f);
        cl.a = g.rnd(0.06f, 0.15f);
        cl.vx = g.rnd(-0.8f, 0.8f);
        g.clouds.push_back(cl);
    }
    for (auto &cl : g.clouds) {
        cl.x += cl.vx * dt;
        if (cl.x < -3) cl.x = worldWidth() + 3;
        if (cl.x > worldWidth() + 3) cl.x = -3;
    }
    for (size_t i = 0; i < g.clouds.size();)
        if (g.clouds[i].alt < g.camBottom - WINDOW_M * 0.8f) g.clouds.erase(g.clouds.begin() + i);
        else ++i;

    // 障碍物
    g.spawnT -= dt;
    if (g.spawnT <= 0) {
        float diff = min(1.0f, g.alt / GOAL_M);                 // 0=地面 1=终点
        // 间隔：开局约 1 秒一个，接近终点不到 0.4 秒一个
        g.spawnT = (1.05f - 0.65f * diff) * g.rnd(0.85f, 1.20f);
        // 中段以后越来越容易“一次来俩”
        int count = 1;
        if (diff > 0.55f && g.rnd(0, 1) < (diff - 0.55f) * 1.20f) count = 2;

        float firstX = g.rnd(1.6f, worldWidth() - 1.6f);
        for (int n = 0; n < count; ++n) {
            Obstacle o;
            float roll = g.rnd(0, 1);
            float gooseP = (g.alt > 40.0f) ? (0.08f + 0.12f * diff) : 0.0f;   // 40 米后开始有白鸽
            o.type = (roll < gooseP) ? 2
                   : (roll < gooseP + 0.55f) ? 0 : 1;
            o.r = (o.type == 0) ? 0.55f : (o.type == 1 ? 1.05f : 0.80f);
            if (o.type == 2) g.geeseSeen++;
            if (n == 0) {
                o.x = firstX;
            } else {                                            // 第二个跟第一个岔开半屏，留出可走的路
                float off = worldWidth() * (0.32f + 0.30f * g.rnd(0, 1));
                o.x = firstX + off;
                while (o.x > worldWidth() - 1.6f) o.x -= worldWidth() - 3.2f;
                o.x = max(1.6f, min(worldWidth() - 1.6f, o.x));
            }
            o.alt = g.camBottom + WINDOW_M * g.rnd(1.0f, 1.5f) + n * g.rnd(0.0f, 5.0f);
            float sp = g.rnd(1.6f, 5.6f) * (1.0f + 0.9f * diff);   // 越高横飘越快
            o.vx = (g.ri(2) ? 1.0f : -1.0f) * sp;
            o.phase = g.rnd(0, 6.28f);
            // 越高，障碍物往下压得越快（大幅加速）
            float rush = powf(diff, 1.7f);
            o.va = -(0.6f + (o.type == 0 ? 7.6f : 5.8f) * rush);
            if (o.type == 2) { o.vx *= 0.40f; o.va = -0.8f; }         // 白鸽先慢慢飘，等发现人
            // 会吐石头的障碍：60 米后出现，越高越常见
            float spitChance = (g.alt > 60.0f) ? (0.06f + 0.30f * diff) : 0.0f;
            if (o.type == 1) spitChance *= 1.20f;                  // 热气球更爱吐
            o.spitter = (o.type != 2) && (g.rnd(0, 1) < spitChance); // 白鸽不扔石头
            o.spitT = g.rnd(0.45f, 1.1f) + n * 0.35f;
            g.obs.push_back(o);
        }
    }
    float gdif = min(1.0f, g.alt / GOAL_M);
    for (auto &o : g.obs) {
        if (o.type == 2) {
            // 白鸽：先慢慢飘 → 看见你低头蓄力 → 用头槌直冲过来（撞上必死，举盾 D 才能挡碎）
            if (o.gstate == GS_DRIFT) {
                o.x += o.vx * dt;
                o.alt += o.va * dt;
                float da = o.alt - g.alt, dgx = o.x - g.x;
                if (da > 0.4f && da < 16.0f && fabsf(dgx) < 11.0f) {
                    o.gstate = GS_NOTICE;
                    o.chargeT = 0.48f - 0.16f * gdif;                // 蓄力时间，给玩家反应
                }
            } else if (o.gstate == GS_NOTICE) {
                o.chargeT -= dt;
                o.alt += o.va * dt * 0.15f;
                if (o.chargeT <= 0) {
                    float ax = g.x + g.vx * 0.22f;                   // 稍微预判你的走位
                    float dx = ax - o.x, dy = g.alt - o.alt;
                    float len = sqrtf(dx * dx + dy * dy) + 0.0001f;
                    float sp = 9.0f + 5.0f * gdif;
                    o.vx = dx / len * sp;
                    o.va = dy / len * sp;
                    o.gstate = GS_RUSH;
                }
            } else {
                // 头槌冲撞中会一直调整方向追着你（所以光侧移躲不掉，得举盾）
                float dx = g.x - o.x, dy = g.alt - o.alt;
                float len = sqrtf(dx * dx + dy * dy) + 0.0001f;
                float sp = sqrtf(o.vx * o.vx + o.va * o.va);
                float tvx = dx / len * sp, tva = dy / len * sp;
                float turn = (7.5f + 4.5f * gdif) * dt;
                float ax = tvx - o.vx, ay = tva - o.va;
                float alen = sqrtf(ax * ax + ay * ay);
                if (alen > turn) { ax = ax / alen * turn; ay = ay / alen * turn; }
                o.vx += ax; o.va += ay;
                float nl = sqrtf(o.vx * o.vx + o.va * o.va) + 0.0001f;
                o.vx = o.vx / nl * sp; o.va = o.va / nl * sp;
                o.x += o.vx * dt;
                o.alt += o.va * dt;
            }
            if (o.x < 0.8f) { o.x = 0.8f; o.vx = fabsf(o.vx); }
            if (o.x > worldWidth() - 0.8f) { o.x = worldWidth() - 0.8f; o.vx = -fabsf(o.vx); }
            continue;
        }
        o.x += o.vx * dt;
        o.alt += o.va * dt;
        if (o.x < 1.0f) { o.x = 1.0f; o.vx = fabsf(o.vx); }
        if (o.x > worldWidth() - 1.0f) { o.x = worldWidth() - 1.0f; o.vx = -fabsf(o.vx); }
    }

    // 碰撞：碰到就死
    bool blockNow = in.block && g.shieldE > 0.02f;
    for (size_t i = 0; i < g.obs.size();) {
        const Obstacle &o = g.obs[i];
        float dx = o.x - g.x;
        float dy = o.alt - g.alt;
        float rr = o.r + 0.45f;
        if (dx * dx + dy * dy < rr * rr) {
            if (o.type == 2 && blockNow) {
                // 举盾顶上去：白鸽被撞碎，人没事（盾也要掉一截能量）
                g.shieldE = max(0.0f, g.shieldE - 0.18f);
                g.blockFlash = 1.0f;
                g.shake = max(g.shake, 0.40f);
                for (int k = 0; k < 18; ++k) {                   // 炸一身白羽毛
                    Particle p;
                    p.x = o.x; p.alt = o.alt;
                    float aa = g.rnd(0, 6.2831853f), sp2 = g.rnd(1.5f, 5.5f);
                    p.vx = cosf(aa) * sp2;
                    p.va = sinf(aa) * sp2 + g.rnd(0.5f, 2.0f);
                    p.maxLife = p.life = g.rnd(0.40f, 0.95f);
                    p.size = g.rnd(2.0f, 4.8f);
                    p.cr = 1.0f; p.cg = 1.0f; p.cb = 1.0f;
                    g.parts.push_back(p);
                }
                g.obs.erase(g.obs.begin() + i);
                g.geeseKilled++;
                continue;
            }
            if (o.type == 2) g.deathByGoose = 1;
            die(g);
            return;
        }
        ++i;
    }

    // ---------- 会扔石头的障碍：先举起/叼起石头，再扔过来 ----------
    {
        float kk = min(1.0f, g.alt / GOAL_M);
        for (auto &o : g.obs) {
            if (!o.spitter) continue;
            if (o.hasRock) {
                o.holdT -= dt;                              // 举着石头蓄力
                if (o.holdT > 0) continue;
                o.hasRock = false;                          // 蓄力结束，扔出去
                o.spitT = (1.60f - 0.80f * kk) * g.rnd(0.85f, 1.20f);
            } else {
                o.spitT -= dt;
                if (o.spitT > 0) continue;
                float d0 = g.alt - o.alt;
                if (d0 < -1.0f || d0 > 20.0f) { o.spitT = 0.25f; continue; }  // 玩家不在下方，先不动手
                o.hasRock = true;                           // 把石头亮出来，给玩家反应时间
                o.holdT = 0.58f - 0.24f * kk;
                continue;
            }
            float dy = g.alt - o.alt;
            float dx = g.x - o.x;
            float len = sqrtf(dx * dx + dy * dy);
            if (len < 0.8f) continue;
            Rock r;
            float sp = 6.4f + 4.4f * kk;
            r.x = o.x + dx / len * (o.r + 0.15f);
            r.alt = o.alt + dy / len * (o.r + 0.15f);
            // 预判玩家横向走位（所以光靠侧移躲不干净，得举盾）
            float tArr = len / sp;
            float leadX = g.vx * tArr * 0.62f;
            float aim = atan2f(dy, dx + leadX) + g.rnd(-0.07f, 0.07f);
            r.vx = cosf(aim) * sp;
            r.va = sinf(aim) * sp;
            r.r = 0.28f;
            r.rot = g.rnd(0, 6.28f);
            r.spin = g.rnd(-7.0f, 7.0f);
            g.rocks.push_back(r);
            for (int i = 0; i < 4; ++i) {                 // 吐出的火星
                Particle p;
                p.x = r.x; p.alt = r.alt;
                p.vx = r.vx * 0.25f + g.rnd(-1.2f, 1.2f);
                p.va = r.va * 0.25f + g.rnd(-1.2f, 1.2f);
                p.maxLife = p.life = g.rnd(0.14f, 0.30f);
                p.size = g.rnd(1.5f, 3.0f);
                p.cr = 1.0f; p.cg = 0.72f; p.cb = 0.35f;
                g.parts.push_back(p);
            }
        }
    }

    // ---------- 盾牌（按住 D）----------
    {
        bool want = in.block && g.shieldE > 0.02f;
        g.shieldOn = want;
        if (want) {
            g.shieldE = max(0.0f, g.shieldE - dt * 0.62f);   // 满能量约 1.6 秒
            g.shieldIdle = 0;
            g.shieldPop = min(1.0f, g.shieldPop + dt * 11.0f);
        } else {
            g.shieldIdle += dt;
            g.shieldPop = max(0.0f, g.shieldPop - dt * 11.0f);
            if (g.shieldIdle > 0.40f) g.shieldE = min(1.0f, g.shieldE + dt * 0.36f);
        }
        if (g.blockFlash > 0) g.blockFlash = max(0.0f, g.blockFlash - dt * 3.4f);
    }

    // ---------- 石头运动 / 与盾牌、玩家的判定 ----------
    for (size_t i = 0; i < g.rocks.size();) {
        Rock &r = g.rocks[i];
        r.x += r.vx * dt;
        r.alt += r.va * dt;
        r.rot += r.spin * dt;
        float dx = r.x - g.x, dy = r.alt - g.alt;
        float d2 = dx * dx + dy * dy;
        if (g.shieldOn && d2 < (0.92f + r.r) * (0.92f + r.r)) {
            // 被盾牌挡下：碎成石屑
            g.blockFlash = 1.0f;
            for (int k = 0; k < 7; ++k) {
                Particle p;
                p.x = r.x; p.alt = r.alt;
                float a = g.rnd(0, 6.2831853f), sp2 = g.rnd(1.0f, 4.0f);
                p.vx = cosf(a) * sp2; p.va = sinf(a) * sp2;
                p.maxLife = p.life = g.rnd(0.22f, 0.45f);
                p.size = g.rnd(1.5f, 3.6f);
                p.cr = 0.86f; p.cg = 0.90f; p.cb = 0.96f;
                g.parts.push_back(p);
            }
            g.rocks.erase(g.rocks.begin() + i);
            continue;
        }
        if (d2 < (0.42f + r.r) * (0.42f + r.r)) { die(g); return; }
        if (r.alt < g.camBottom - 6.0f || r.x < -5.0f || r.x > worldWidth() + 5.0f) {
            g.rocks.erase(g.rocks.begin() + i);
            continue;
        }
        ++i;
    }

    // 清理已经落到镜头下方的
    for (size_t i = 0; i < g.obs.size();)
        if (g.obs[i].alt < g.camBottom - WINDOW_M * 0.5f) g.obs.erase(g.obs.begin() + i);
        else ++i;

    // 尾焰粒子
    if (g.vy > 3.0f && g.ri(3) == 0) {
        Particle p;
        p.x = g.x + g.rnd(-0.12f, 0.12f);
        p.alt = g.alt - 0.9f;
        p.vx = g.rnd(-0.5f, 0.5f);
        p.va = g.rnd(-3.5f, -1.2f);
        p.maxLife = p.life = g.rnd(0.18f, 0.4f);
        p.size = g.rnd(1.5f, 3.4f);
        p.cr = 0.55f; p.cg = 0.85f; p.cb = 1.0f;
        g.parts.push_back(p);
    }

    if (g.alt >= GOAL_M) {
        g.alt = GOAL_M;
        g.state = GS_WIN;
        g.deathT = 0;
        audioWin();                                 // 通关：耶
        if (g.best < 0 || g.elapsed < g.best) {
            g.best = g.elapsed;
            g.newBest = true;
            saveBestRecord(g.best);   // 通关才记录；撞死不会走到这里
        }
        boom(g, 1.0f, 0.86f, 0.35f, 40, 1.0f);
    }
}

// ----------------------------- 绘图小工具 -----------------------------
static double nowSeconds() {
    static chrono::steady_clock::time_point t0 = chrono::steady_clock::now();
    return chrono::duration<double>(chrono::steady_clock::now() - t0).count();
}

static void setFill(CGContextRef c, float r, float g, float b, float a) {
    CGContextSetRGBFillColor(c, r, g, b, a);
}
static void setStroke(CGContextRef c, float r, float g, float b, float a) {
    CGContextSetRGBStrokeColor(c, r, g, b, a);
}
static void roundRect(CGContextRef c, CGFloat x, CGFloat y, CGFloat w, CGFloat h, CGFloat r) {
    CGPathRef p = CGPathCreateWithRoundedRect(CGRectMake(x, y, w, h), r, r, NULL);
    CGContextAddPath(c, p);
    CGPathRelease(p);
}
static void circle(CGContextRef c, CGFloat x, CGFloat y, CGFloat r) {
    CGContextFillEllipseInRect(c, CGRectMake(x - r, y - r, r * 2, r * 2));
}
static void ellipse(CGContextRef c, CGFloat x, CGFloat y, CGFloat rx, CGFloat ry) {
    CGContextFillEllipseInRect(c, CGRectMake(x - rx, y - ry, rx * 2, ry * 2));
}
static void line(CGContextRef c, CGFloat x1, CGFloat y1, CGFloat x2, CGFloat y2) {
    CGContextMoveToPoint(c, x1, y1);
    CGContextAddLineToPoint(c, x2, y2);
    CGContextStrokePath(c);
}

// 文字（左下角对齐；align: 0 左 1 中 2 右）
static void drawText(CGContextRef /*unused*/, NSString *s, CGFloat x, CGFloat y, CGFloat size,
                     float r, float g, float b, float a, bool bold, int align) {
    NSFont *font = bold ? [NSFont boldSystemFontOfSize:size] : [NSFont systemFontOfSize:size];
    NSColor *col = [NSColor colorWithSRGBRed:r green:g blue:b alpha:a];
    NSDictionary *attrs = @{ NSFontAttributeName: font, NSForegroundColorAttributeName: col };
    NSSize sz = [s sizeWithAttributes:attrs];
    if (align == 1) x -= sz.width * 0.5;
    else if (align == 2) x -= sz.width;
    [s drawAtPoint:NSMakePoint(x, y) withAttributes:attrs];
}

static CGFloat textWidth(const char *utf8, CGFloat size, bool bold) {
    NSString *s = [NSString stringWithUTF8String:utf8];
    if (!s) return 0;
    NSFont *font = bold ? [NSFont boldSystemFontOfSize:size] : [NSFont systemFontOfSize:size];
    return [s sizeWithAttributes:@{ NSFontAttributeName: font }].width;
}

static void drawTextC(CGContextRef c, const char *utf8, CGFloat x, CGFloat y, CGFloat size,
                      float r, float g, float b, float a, bool bold, int align) {
    NSString *s = [NSString stringWithUTF8String:utf8];
    if (s) drawText(c, s, x, y, size, r, g, b, a, bold, align);
}

// 把正文按行拆开（去掉 \r）
static void splitIntoLines(const string &t, vector<string> &out) {
    out.clear();
    string cur;
    for (char ch : t) {
        if (ch == '\n') { out.push_back(cur); cur.clear(); }
        else if (ch != '\r') cur.push_back(ch);
    }
    out.push_back(cur);
}

// 按“字符”截断 UTF-8 串，避免把一个汉字截成半个字节
static string utf8Prefix(const string &s, int maxChars) {
    int n = 0; size_t i = 0;
    for (; i < s.size(); ++i) {
        if ((s[i] & 0xC0) != 0x80) { if (n >= maxChars) break; ++n; }
    }
    return s.substr(0, i);
}

static bool isRegularFile(const char *p) {
    if (!p || !*p) return false;
    NSString *s = [NSString stringWithUTF8String:p];
    if (!s) return false;
    NSFileManager *fm = [NSFileManager defaultManager];
    BOOL dir = NO;
    return [fm fileExistsAtPath:s isDirectory:&dir] && !dir;
}

// 载入拖入 / 命令行传入的文件：读文件名、大小和 UTF-8 正文
static void loadOpenedFile(const char *pathUtf8) {
    if (!pathUtf8 || !*pathUtf8) return;
    NSString *p = [NSString stringWithUTF8String:pathUtf8];
    if (!p) return;
    g_filePath = pathUtf8;
    g_fileName = [p lastPathComponent].UTF8String ?: "";
    NSFileManager *fm = [NSFileManager defaultManager];
    BOOL dir = NO;
    if (![fm fileExistsAtPath:p isDirectory:&dir] || dir) {
        g_fileSize = -2;
        g_fileText = "";
        g_fileLines.clear();
        g_panelOpen = true;
        printf("打不开文件: %s\n", pathUtf8);
        return;
    }
    NSData *d = [fm contentsAtPath:p];
    g_fileSize = (long long)d.length;
    NSString *s = [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
    if (s) {
        g_fileText = s.UTF8String ?: "";
    } else {
        g_fileText = "(二进制文件，不显示正文)";
    }
    splitIntoLines(g_fileText, g_fileLines);
    g_panelOpen = true;
    g_panelCloseRect = CGRectZero;
    g_panelPillRect = CGRectZero;
    printf("已打开文件: %s (%lld 字节)\n", pathUtf8, g_fileSize);
}

// 星星（固定一张表，避免每帧随机抖动）
struct Star { float x, alt, r, tw; };
static const vector<Star> &starTable() {
    static vector<Star> t;
    if (t.empty()) {
        mt19937 rng(777u);
        for (int i = 0; i < 260; ++i) {          // 铺满整个 0～1000 米
            Star s;
            s.x = (rng() % 10000) / 10000.0f * (float)C_W;
            s.alt = (rng() % 10000) / 10000.0f * (GOAL_M + 80.0f) - 40.0f;
            s.r = 0.8f + (rng() % 1000) / 1000.0f * 1.3f;
            s.tw = (rng() % 10000) / 10000.0f * 6.28f;
            t.push_back(s);
        }
    }
    return t;
}

// ----------------------------- 主绘制 -----------------------------
static void drawGame(CGContextRef c, Game &g, double now) {
    const CGFloat W = C_W, H = C_H, HUD = C_HUD;
    const CGFloat playTop = H, playBottom = HUD;
    const float ptm = PT_M;

    auto yFor = [&](float a) { return playBottom + (a - g.camBottom) * ptm; };
    auto xFor = [&](float mx) { return (CGFloat)(mx * ptm); };

    // ---------- 天空 ----------
    float k = powf(min(1.0f, max(0.0f, g.alt / GOAL_M)), 0.55f);
    float topR, topG, topB, botR, botG, botB;
    if (k < 0.5f) {
        float u = k / 0.5f;
        topR = 0.33f + (0.14f - 0.33f) * u; topG = 0.62f + (0.42f - 0.62f) * u; topB = 0.92f + (0.86f - 0.92f) * u;
        botR = 0.82f + (0.62f - 0.82f) * u; botG = 0.91f + (0.80f - 0.91f) * u; botB = 0.98f + (0.95f - 0.98f) * u;
    } else {
        float u = (k - 0.5f) / 0.5f;
        topR = 0.14f + (0.03f - 0.14f) * u; topG = 0.42f + (0.05f - 0.42f) * u; topB = 0.86f + (0.22f - 0.86f) * u;
        botR = 0.62f + (0.16f - 0.62f) * u; botG = 0.80f + (0.22f - 0.80f) * u; botB = 0.95f + (0.50f - 0.95f) * u;
    }
    {
        CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
        CGFloat comps[8] = { botR, botG, botB, 1, topR, topG, topB, 1 };
        CGFloat locs[2] = { 0, 1 };
        CGGradientRef gr = CGGradientCreateWithColorComponents(cs, comps, locs, 2);
        CGContextDrawLinearGradient(c, gr, CGPointMake(0, playBottom), CGPointMake(0, playTop), 0);
        CGGradientRelease(gr);
        CGColorSpaceRelease(cs);
    }

    // 星星（越高越多）
    {
        float starA = min(1.0f, max(0.0f, (g.alt - GOAL_M * 0.22f) / (GOAL_M * 0.30f)));
        if (starA > 0.01f) {
            for (const auto &s : starTable()) {
                CGFloat y = yFor(s.alt);
                if (y < playBottom || y > playTop) continue;
                float tw = 0.55f + 0.45f * sinf((float)now * 1.6f + s.tw);
                setFill(c, 1, 1, 1, 0.75f * starA * tw);
                circle(c, s.x, y, s.r);
            }
        }
    }

    // 太阳（屏幕空间，带一点视差）
    {
        float sunA = 1.0f - k * 0.95f;
        CGFloat sx = W * 0.80f;
        CGFloat sy = playTop - 150.0f + g.camBottom * 3.0f;
        if (sy > playBottom + 20 && sy < playTop + 160) {
            CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
            CGFloat comps[8] = { 1, 0.96f, 0.78f, 0.40f * sunA, 1, 0.96f, 0.78f, 0.0f };
            CGFloat locs[2] = { 0, 1 };
            CGGradientRef gr = CGGradientCreateWithColorComponents(cs, comps, locs, 2);
            CGContextDrawRadialGradient(c, gr, CGPointMake(sx, sy), 0, CGPointMake(sx, sy), 150, 0);
            CGGradientRelease(gr);
            CGColorSpaceRelease(cs);
            setFill(c, 1, 0.98f, 0.88f, 0.95f * sunA);
            circle(c, sx, sy, 36);
        }
    }

    // 风线（只有镜头在动的时候才出现，增加速度感）
    {
        float speed = max(0.0f, min(1.0f, (g.vy - 2.0f) / 5.0f));
        if (speed > 0.02f && g.state == GS_PLAY) {
            for (int i = 0; i < 18; ++i) {
                float yy = playTop - fmodf((float)(g.camBottom * 52.0f + i * 119.0f), (float)(playTop - playBottom));
                float xx = (float)(i * 173 + (i % 4) * 57);
                while (xx > W - 10) xx -= (float)W;
                float len = 9.0f + (i % 4) * 6.0f;
                setStroke(c, 1, 1, 1, 0.035f + 0.05f * speed);
                CGContextSetLineWidth(c, 1.4f);
                CGContextSetLineCap(c, kCGLineCapRound);
                line(c, xx, yy, xx, yy + len);
            }
        }
    }

    // ---------- 云 ----------
    for (const auto &cl : g.clouds) {
        CGFloat y = yFor(cl.alt);
        CGFloat x = xFor(cl.x);
        CGFloat r = cl.r * ptm;
        if (y < playBottom - r || y > playTop + r) continue;
        setFill(c, 1, 1, 1, cl.a * 0.55f);
        ellipse(c, x, y - r * 0.34f, r * 1.55f, r * 0.42f);
        setFill(c, 1, 1, 1, cl.a);
        circle(c, x, y, r);
        circle(c, x - r * 0.85f, y - r * 0.22f, r * 0.74f);
        circle(c, x + r * 0.92f, y - r * 0.18f, r * 0.66f);
        circle(c, x + r * 0.22f, y + r * 0.52f, r * 0.58f);
        circle(c, x - r * 0.46f, y + r * 0.34f, r * 0.42f);
        setFill(c, 1, 1, 1, cl.a * 0.5f);
        circle(c, x - r * 0.2f, y + r * 0.1f, r * 0.9f);
    }

    // ---------- 地面 ----------
    {
        CGFloat gy = yFor(0);
        if (gy > playBottom - 6) {
            // 远山
            setFill(c, 0.13f, 0.36f, 0.40f, 1);
            CGContextMoveToPoint(c, 0, gy - 20);
            CGContextAddLineToPoint(c, W * 0.16f, gy + 46);
            CGContextAddLineToPoint(c, W * 0.34f, gy - 6);
            CGContextAddLineToPoint(c, W * 0.52f, gy + 62);
            CGContextAddLineToPoint(c, W * 0.72f, gy - 4);
            CGContextAddLineToPoint(c, W * 0.88f, gy + 40);
            CGContextAddLineToPoint(c, W, gy - 10);
            CGContextAddLineToPoint(c, W, playBottom - 40);
            CGContextAddLineToPoint(c, 0, playBottom - 40);
            CGContextClosePath(c);
            CGContextFillPath(c);
            // 草地
            setFill(c, 0.22f, 0.53f, 0.28f, 1);
            roundRect(c, -10, gy - 60, W + 20, 70, 0);
            CGContextFillPath(c);
            // 树
            for (int i = 0; i < 9; ++i) {
                CGFloat tx = 40 + i * 88 + (i % 3) * 11;
                CGFloat ty = gy + 2;
                setFill(c, 0.13f, 0.38f, 0.22f, 1);
                CGContextMoveToPoint(c, tx, ty + 34);
                CGContextAddLineToPoint(c, tx - 15, ty - 6);
                CGContextAddLineToPoint(c, tx + 15, ty - 6);
                CGContextClosePath(c);
                CGContextFillPath(c);
            }
        }
    }

    // ---------- 终点线 ----------
    {
        CGFloat fy = yFor(GOAL_M);
        if (fy > playBottom - 60 && fy < playTop + 80) {
            CGFloat bh = 16;
            for (int i = 0; i * 18 < W; ++i) {
                for (int row = 0; row < 2; ++row) {
                    bool dark = ((i + row) % 2 == 0);
                    if (dark) setFill(c, 0.10f, 0.10f, 0.12f, 0.92f);
                    else      setFill(c, 1, 1, 1, 0.95f);
                    CGContextFillRect(c, CGRectMake(i * 18, fy - bh + row * (bh / 2), 18, bh / 2));
                }
            }
            // 两侧旗杆
            setFill(c, 0.85f, 0.85f, 0.88f, 1);
            CGContextFillRect(c, CGRectMake(6, fy - 70, 5, 86));
            CGContextFillRect(c, CGRectMake(W - 11, fy - 70, 5, 86));
            if (g.state != GS_WIN) {
                setFill(c, 1.0f, 0.78f, 0.2f, 0.96f);
                roundRect(c, 20, fy + 20, 178, 33, 16);
                CGContextFillPath(c);
                drawTextC(c, "终点 1000 米", 109, fy + 28, 16, 0.12f, 0.12f, 0.16f, 1, true, 1);
            }
        }
    }

    // 撞击冲击波
    if (g.ring > 0.001f) {
        float r = (1.0f - g.ring) * 3.2f + 0.5f;
        setStroke(c, 1.0f, 0.92f, 0.80f, powf(g.ring, 1.4f) * 0.85f);
        CGContextSetLineWidth(c, 3.0);
        CGContextAddEllipseInRect(c, CGRectMake(xFor(g.hitX) - r * ptm, yFor(g.hitAlt) - r * ptm,
                                                r * 2 * ptm, r * 2 * ptm));
        CGContextStrokePath(c);
    }

    // ---------- 障碍物 ----------
    for (const auto &o : g.obs) {
        CGFloat y = yFor(o.alt);
        CGFloat x = xFor(o.x);
        CGFloat r = o.r * ptm;
        if (y < playBottom - r * 2 || y > playTop + r * 2) continue;

        if (o.type == 0) {
            // 小鸟：身体 + 扇动的翅膀
            float flap = sinf((float)now * 9.0f + o.phase);
            setFill(c, 0.16f, 0.19f, 0.27f, 1);
            CGFloat wr = r * (0.85f + 0.35f * flap);
            CGContextMoveToPoint(c, x, y);
            CGContextAddQuadCurveToPoint(c, x - r * 1.6f, y + wr * 1.1f, x - r * 2.1f, y - r * 0.2f);
            CGContextAddQuadCurveToPoint(c, x - r * 1.2f, y + r * 0.1f, x, y);
            CGContextFillPath(c);
            CGContextMoveToPoint(c, x, y);
            CGContextAddQuadCurveToPoint(c, x + r * 1.6f, y + wr * 1.1f, x + r * 2.1f, y - r * 0.2f);
            CGContextAddQuadCurveToPoint(c, x + r * 1.2f, y + r * 0.1f, x, y);
            CGContextFillPath(c);
            setFill(c, 0.16f, 0.19f, 0.27f, 1);
            ellipse(c, x, y, r * 0.62f, r * 0.5f);
            setFill(c, 1, 1, 1, 0.9f);
            circle(c, x + r * 0.22f, y + r * 0.12f, r * 0.12f);
            setFill(c, 0.95f, 0.55f, 0.15f, 1);
            CGContextMoveToPoint(c, x + r * 0.55f, y + r * 0.04f);
            CGContextAddLineToPoint(c, x + r * 0.95f, y - r * 0.02f);
            CGContextAddLineToPoint(c, x + r * 0.55f, y - r * 0.14f);
            CGContextClosePath(c);
            CGContextFillPath(c);
            // 嘴里叼着石头（叼着才吐）
            if (o.hasRock) {
                CGFloat bx = x + r * 1.10f, by = y - r * 0.02f, br = r * 0.42f;
                float q = 1.0f + 0.05f * sinf((float)now * 15.0f + o.phase);
                setFill(c, 0.42f, 0.45f, 0.52f, 1);           // 嘴里的石头
                circle(c, bx, by, br * 0.80f * q);
                setFill(c, 0.60f, 0.63f, 0.69f, 1);
                circle(c, bx + br * 0.16f, by + br * 0.10f, br * 0.52f * q);
                setFill(c, 0.78f, 0.80f, 0.84f, 1);           // 受光的小亮点
                circle(c, bx - br * 0.22f, by + br * 0.24f, br * 0.24f * q);
            }
        } else if (o.type == 2) {
            // 白鸽：圆身子、小圆头、短嘴。发现你就低头蓄力，然后用头槌直冲过来
            float dir = (o.vx >= 0) ? 1.0f : -1.0f;
            CGFloat bob = sinf((float)now * 6.0f + o.phase) * r * 0.05f;
            float flap = sinf((float)now * 9.0f + o.phase);
            CGContextSaveGState(c);
            CGContextTranslateCTM(c, x, y);
            CGContextScaleCTM(c, dir, 1.0f);

            if (o.gstate == GS_RUSH) {                        // 头槌冲撞时的速度线
                setStroke(c, 1, 1, 1, 0.50f);
                CGContextSetLineWidth(c, (CGFloat)max(1.5, (double)r * 0.09));
                for (int t = 0; t < 3; ++t) {
                    CGFloat yy = (t - 1) * r * 0.30f;
                    line(c, -r * (1.55f + 0.24f * t), yy, -r * 0.88f, yy);
                }
            }

            // 头的位置随状态变：飘着（抬头）→ 发现（后仰蓄力）→ 冲撞（前伸头槌）
            CGFloat hx2, hy2;
            if (o.gstate == GS_DRIFT)        { hx2 = r * 0.50f; hy2 = r * 0.52f + bob; }
            else if (o.gstate == GS_NOTICE)  { hx2 = r * 0.28f; hy2 = r * 0.74f + bob; }
            else                             { hx2 = r * 0.92f; hy2 = r * 0.28f + bob; }

            // 深色描边：不然白鸽在浅色天上糊成一片
            setFill(c, 0.13f, 0.15f, 0.19f, 1);
            ellipse(c, 0, bob, r * 0.66f, r * 0.52f);                 // 身体描边
            CGContextMoveToPoint(c, -r * 0.50f, r * 0.10f + bob);     // 尾巴描边
            CGContextAddLineToPoint(c, -r * 1.02f, r * 0.30f + bob);
            CGContextAddLineToPoint(c, -r * 0.54f, -r * 0.18f + bob);
            CGContextClosePath(c);
            CGContextFillPath(c);
            setStroke(c, 0.13f, 0.15f, 0.19f, 1);                     // 短脖子描边
            CGContextSetLineWidth(c, (CGFloat)max(4.5, (double)r * 0.34));
            line(c, r * 0.22f, r * 0.12f + bob, hx2, hy2);
            setFill(c, 0.13f, 0.15f, 0.19f, 1);
            circle(c, hx2, hy2, r * 0.31f);                           // 头描边

            // 白色本体
            setFill(c, 1, 1, 1, 1);
            ellipse(c, 0, bob, r * 0.60f, r * 0.46f);
            CGContextMoveToPoint(c, -r * 0.48f, r * 0.08f + bob);     // 尾巴
            CGContextAddLineToPoint(c, -r * 0.92f, r * 0.24f + bob);
            CGContextAddLineToPoint(c, -r * 0.50f, -r * 0.14f + bob);
            CGContextClosePath(c);
            CGContextFillPath(c);
            setFill(c, 0.90f, 0.93f, 0.97f, 1);                // 翅膀暗面（带一点扇动）
            ellipse(c, -r * 0.08f, -r * 0.08f + bob, r * 0.42f, r * (0.22f + 0.05f * flap));
            setStroke(c, 1, 1, 1, 1);
            CGContextSetLineWidth(c, (CGFloat)max(3.0, (double)r * 0.24));
            line(c, r * 0.22f, r * 0.12f + bob, hx2, hy2);
            setFill(c, 1, 1, 1, 1);
            circle(c, hx2, hy2, r * 0.27f);                     // 圆脑袋

            // 短嘴（鸽喙，灰褐色小三角）
            setFill(c, 0.62f, 0.55f, 0.50f, 1);
            CGContextMoveToPoint(c, hx2 + r * 0.18f, hy2 + r * 0.08f);
            CGContextAddLineToPoint(c, hx2 + r * 0.48f, hy2 + r * 0.01f);
            CGContextAddLineToPoint(c, hx2 + r * 0.18f, hy2 - r * 0.07f);
            CGContextClosePath(c);
            CGContextFillPath(c);

            // 眼睛
            setFill(c, 0.12f, 0.13f, 0.16f, 1);
            circle(c, hx2 + r * 0.09f, hy2 + r * 0.09f, r * 0.055f);
            if (o.gstate >= GS_NOTICE) {                       // 盯上你了：瞪眼
                setFill(c, 0.95f, 0.28f, 0.20f, 1);
                circle(c, hx2 + r * 0.09f, hy2 + r * 0.09f, r * 0.095f);
                setFill(c, 1, 1, 1, 1);
                circle(c, hx2 + r * 0.10f, hy2 + r * 0.09f, r * 0.055f);
                setFill(c, 0.12f, 0.13f, 0.16f, 1);
                circle(c, hx2 + r * 0.11f, hy2 + r * 0.09f, r * 0.035f);
                if (o.gstate == GS_NOTICE) {                   // 还没冲：头上冒个感叹号
                    setFill(c, 1.0f, 0.82f, 0.22f, 1);
                    roundRect(c, hx2 - r * 0.06f, hy2 + r * 0.46f, r * 0.13f, r * 0.36f, r * 0.05f);
                    CGContextFillPath(c);
                    circle(c, hx2 + r * 0.005f, hy2 + r * 0.36f, r * 0.075f);
                }
            }
            CGContextRestoreGState(c);
        } else {
            // 热气球：球体 + 吊篮
            int idx = (int)(o.phase * 10) % 3;
            float cr[3] = { 0.92f, 0.35f, 0.98f };
            float cg[3] = { 0.30f, 0.55f, 0.62f };
            float cb[3] = { 0.32f, 0.86f, 0.35f };
            CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
            CGFloat comps[8] = { cr[idx] * 1.15f, cg[idx] * 1.15f, cb[idx] * 1.15f, 1,
                                 cr[idx] * 0.65f, cg[idx] * 0.65f, cb[idx] * 0.65f, 1 };
            CGFloat locs[2] = { 0, 1 };
            CGGradientRef gr = CGGradientCreateWithColorComponents(cs, comps, locs, 2);
            CGContextSaveGState(c);
            CGContextAddEllipseInRect(c, CGRectMake(x - r * 0.85f, y - r * 0.55f, r * 1.7f, r * 1.7f));
            CGContextClip(c);
            CGContextDrawLinearGradient(c, gr, CGPointMake(x - r, y + r), CGPointMake(x + r, y - r * 0.6f), 0);
            CGContextRestoreGState(c);
            CGGradientRelease(gr);
            CGColorSpaceRelease(cs);
            // 高光
            setFill(c, 1, 1, 1, 0.35f);
            ellipse(c, x - r * 0.30f, y + r * 0.42f, r * 0.22f, r * 0.32f);
            // 绳索 + 吊篮
            setStroke(c, 0.35f, 0.28f, 0.2f, 0.9f);
            CGContextSetLineWidth(c, 1.6f);
            line(c, x - r * 0.42f, y - r * 0.48f, x - r * 0.22f, y - r * 0.90f);
            line(c, x + r * 0.42f, y - r * 0.48f, x + r * 0.22f, y - r * 0.90f);
            setFill(c, 0.55f, 0.38f, 0.20f, 1);
            roundRect(c, x - r * 0.26f, y - r * 1.16f, r * 0.52f, r * 0.28f, 2);
            CGContextFillPath(c);
            // 吊篮里的小人（扔石头的那位）
            setFill(c, 0.26f, 0.50f, 0.90f, 1);                       // 蓝衣服身子
            roundRect(c, x - r * 0.13f, y - r * 1.15f, r * 0.26f, r * 0.36f, 2);
            CGContextFillPath(c);
            setFill(c, 0.98f, 0.80f, 0.62f, 1);                       // 脑袋
            circle(c, x, y - r * 0.71f, r * 0.145f);
            setFill(c, 0.20f, 0.22f, 0.28f, 1);                       // 头发
            CGContextAddArc(c, x, y - r * 0.725f, r * 0.148f, 0.15f, 3.14159f - 0.15f, 0);
            CGContextFillPath(c);
            CGFloat sx = x + r * 0.10f, sy = y - r * 0.86f;           // 肩
            CGFloat hx = o.hasRock ? (x + r * 0.37f) : (x + r * 0.24f);
            CGFloat hy = o.hasRock ? (y - r * 0.52f) : (y - r * 0.74f);
            setStroke(c, 0.98f, 0.80f, 0.62f, 1);                     // 手臂
            CGContextSetLineWidth(c, (CGFloat)max(2.0, (double)r * 0.075));
            line(c, sx, sy, hx, hy);
            if (o.hasRock) {                                          // 举在手里的石头
                setFill(c, 0.42f, 0.45f, 0.52f, 1);
                circle(c, hx, hy, r * 0.13f);
                setFill(c, 0.60f, 0.63f, 0.69f, 1);
                circle(c, hx + r * 0.02f, hy + r * 0.02f, r * 0.085f);
                setFill(c, 0.78f, 0.80f, 0.84f, 1);
                circle(c, hx - r * 0.04f, hy + r * 0.05f, r * 0.035f);
            }
        }
        // 已经举起/叼起石头的：套一圈橙色脉冲光，提醒玩家该举盾了
        if (o.hasRock) {
            float pu = 0.5f + 0.5f * sinf((float)now * 6.0f + o.phase);
            setStroke(c, 1.0f, 0.66f, 0.26f, 0.30f + 0.45f * pu);
            CGContextSetLineWidth(c, 2.0);
            CGContextAddEllipseInRect(c, CGRectMake(x - r * 1.12f, y - r * 1.12f, r * 2.24f, r * 2.24f));
            CGContextStrokePath(c);
        }
    }

    // ---------- 石头 ----------
    for (const auto &r : g.rocks) {
        CGFloat y = yFor(r.alt);
        CGFloat x = xFor(r.x);
        CGFloat k = r.r * ptm;
        if (y < playBottom - 40 || y > playTop + 40) continue;
        // 拖尾
        for (int t = 3; t >= 1; --t) {
            setFill(c, 0.74f, 0.78f, 0.84f, 0.06f * (float)(4 - t));
            circle(c, x - r.vx * ptm * 0.035f * t, y - r.va * ptm * 0.035f * t, k * (1.0f - 0.12f * t));
        }
        CGContextSaveGState(c);
        CGContextTranslateCTM(c, x, y);
        CGContextRotateCTM(c, r.rot);
        CGContextMoveToPoint(c, -0.95f * k, -0.16f * k);
        CGContextAddLineToPoint(c, -0.58f * k, 0.62f * k);
        CGContextAddLineToPoint(c, -0.10f * k, 0.98f * k);
        CGContextAddLineToPoint(c, 0.52f * k, 0.66f * k);
        CGContextAddLineToPoint(c, 0.92f * k, 0.06f * k);
        CGContextAddLineToPoint(c, 0.46f * k, -0.72f * k);
        CGContextAddLineToPoint(c, -0.24f * k, -0.95f * k);
        CGContextClosePath(c);
        setFill(c, 0.46f, 0.49f, 0.55f, 1.0f);
        CGContextFillPath(c);
        setStroke(c, 0.24f, 0.26f, 0.31f, 0.95f);
        CGContextSetLineWidth(c, 1.6);
        CGContextMoveToPoint(c, -0.95f * k, -0.16f * k);
        CGContextAddLineToPoint(c, -0.58f * k, 0.62f * k);
        CGContextAddLineToPoint(c, -0.10f * k, 0.98f * k);
        CGContextAddLineToPoint(c, 0.52f * k, 0.66f * k);
        CGContextAddLineToPoint(c, 0.92f * k, 0.06f * k);
        CGContextAddLineToPoint(c, 0.46f * k, -0.72f * k);
        CGContextAddLineToPoint(c, -0.24f * k, -0.95f * k);
        CGContextClosePath(c);
        CGContextStrokePath(c);
        setFill(c, 0.78f, 0.81f, 0.87f, 0.75f);
        ellipse(c, -0.22f * k, 0.28f * k, 0.20f * k, 0.14f * k);
        CGContextRestoreGState(c);
    }

    // ---------- 玩家 ----------
    {
        CGFloat px = xFor(g.x);
        CGFloat py = yFor(g.alt);
        float tilt = max(-0.35f, min(0.35f, g.vx * 0.035f));
        bool flick = (g.state == GS_DEAD);

        CGContextSaveGState(c);
        CGContextTranslateCTM(c, px, py);
        CGContextRotateCTM(c, tilt);
        CGContextScaleCTM(c, 1.2, 1.2);

        if (!flick) {
            CGFloat u = ptm;   // 1 米 = u 点
            float w1 = sinf((float)now * 7.0f) * 0.10f;

            // 背景柔光，让角色从天空里跳出来
            {
                CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
                CGFloat comps[8] = { 1, 1, 1, 0.10f, 1, 1, 1, 0.0f };
                CGFloat locs[2] = { 0, 1 };
                CGGradientRef gr = CGGradientCreateWithColorComponents(cs, comps, locs, 2);
                CGContextDrawRadialGradient(c, gr, CGPointMake(0, 0), 0, CGPointMake(0, 0), 1.2f * u, 0);
                CGGradientRelease(gr);
                CGColorSpaceRelease(cs);
            }

            // 披风（用多边形画，形状可控）
            {
                CGFloat w = w1 * 4.0f;              // 飘动幅度（米）
                setFill(c, 0.72f, 0.16f, 0.18f, 1);
                CGContextMoveToPoint(c, 0.22f * u, 0.46f * u);
                CGContextAddLineToPoint(c, (0.10f + w) * u, -0.10f * u);
                CGContextAddLineToPoint(c, (-0.04f + w * 1.6f) * u, -0.58f * u);
                CGContextAddLineToPoint(c, (-0.34f + w * 2.2f) * u, -0.96f * u);
                CGContextAddLineToPoint(c, (-0.50f + w) * u, -0.44f * u);
                CGContextAddLineToPoint(c, (-0.26f) * u, 0.08f * u);
                CGContextClosePath(c);
                CGContextFillPath(c);

                setFill(c, 0.93f, 0.30f, 0.28f, 1);
                CGContextMoveToPoint(c, 0.18f * u, 0.42f * u);
                CGContextAddLineToPoint(c, (0.06f + w) * u, -0.08f * u);
                CGContextAddLineToPoint(c, (-0.04f + w * 1.6f) * u, -0.52f * u);
                CGContextAddLineToPoint(c, (-0.26f + w * 2.0f) * u, -0.84f * u);
                CGContextAddLineToPoint(c, (-0.38f + w) * u, -0.40f * u);
                CGContextAddLineToPoint(c, (-0.20f) * u, 0.06f * u);
                CGContextClosePath(c);
                CGContextFillPath(c);
            }

            // 腿 + 鞋
            CGContextSetLineCap(c, kCGLineCapRound);
            setStroke(c, 0.16f, 0.20f, 0.34f, 1);
            CGContextSetLineWidth(c, 0.18f * u);
            line(c, -0.09f * u, -0.08f * u, (-0.17f - w1) * u, -0.70f * u);
            line(c, 0.09f * u, -0.08f * u, (0.17f + w1) * u, -0.68f * u);
            setFill(c, 0.10f, 0.11f, 0.16f, 1);
            ellipse(c, (-0.18f - w1) * u, -0.75f * u, 0.11f * u, 0.07f * u);
            ellipse(c, (0.18f + w1) * u, -0.73f * u, 0.11f * u, 0.07f * u);

            // 身体
            setFill(c, 0.22f, 0.47f, 0.93f, 1);
            roundRect(c, -0.23f * u, -0.10f * u, 0.46f * u, 0.74f * u, 0.17f * u);
            CGContextFillPath(c);
            setFill(c, 1, 1, 1, 0.18f);
            roundRect(c, -0.17f * u, 0.18f * u, 0.13f * u, 0.40f * u, 0.06f * u);
            CGContextFillPath(c);
            // 腰带
            setFill(c, 0.96f, 0.78f, 0.28f, 1);
            CGContextFillRect(c, CGRectMake(-0.23f * u, -0.04f * u, 0.46f * u, 0.10f * u));

            // 手臂（向上举）
            setStroke(c, 0.22f, 0.47f, 0.93f, 1);
            CGContextSetLineWidth(c, 0.15f * u);
            line(c, -0.19f * u, 0.44f * u, -0.42f * u, 0.82f * u);
            line(c, 0.19f * u, 0.44f * u, 0.42f * u, 0.82f * u);
            setFill(c, 0.99f, 0.82f, 0.66f, 1);
            circle(c, -0.44f * u, 0.85f * u, 0.09f * u);
            circle(c, 0.44f * u, 0.85f * u, 0.09f * u);

            // 头
            setFill(c, 0.99f, 0.83f, 0.68f, 1);
            circle(c, 0, 0.62f * u, 0.27f * u);
            // 头发
            setFill(c, 0.14f, 0.13f, 0.18f, 1);
            CGContextMoveToPoint(c, -0.27f * u, 0.66f * u);
            CGContextAddQuadCurveToPoint(c, 0, 1.02f * u, 0.27f * u, 0.66f * u);
            CGContextAddQuadCurveToPoint(c, 0, 0.84f * u, -0.27f * u, 0.66f * u);
            CGContextFillPath(c);
            // 眼睛（看向前进方向）
            setFill(c, 0.12f, 0.12f, 0.16f, 1);
            circle(c, -0.09f * u, 0.60f * u, 0.036f * u);
            circle(c, 0.09f * u, 0.60f * u, 0.036f * u);
            // 笑
            setStroke(c, 0.55f, 0.32f, 0.24f, 0.9f);
            CGContextSetLineWidth(c, 0.028f * u);
            CGContextMoveToPoint(c, -0.06f * u, 0.52f * u);
            CGContextAddQuadCurveToPoint(c, 0, 0.48f * u, 0.06f * u, 0.52f * u);
            CGContextStrokePath(c);

            // 脚下推力
            if (g.vy > 3.0f) {
                setFill(c, 0.60f, 0.88f, 1.0f, 0.32f);
                ellipse(c, 0, -0.92f * u, 0.18f * u, 0.34f * u);
                setFill(c, 0.85f, 0.96f, 1.0f, 0.55f);
                ellipse(c, 0, -0.86f * u, 0.09f * u, 0.20f * u);
            }
        }
        CGContextRestoreGState(c);
    }

    // ---------- 盾牌（格挡特效）----------
    if (g.shieldPop > 0.01f) {
        CGFloat px = xFor(g.x);
        CGFloat py = yFor(g.alt) + 0.10f * ptm;
        float pop = g.shieldPop;
        CGFloat u = ptm * (0.68f + 0.16f * pop);
        float pulse = 0.85f + 0.15f * sinf((float)now * 9.0f);

        CGContextSaveGState(c);
        CGContextTranslateCTM(c, px, py);

        // 外层柔光
        {
            CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
            CGFloat comps[8] = { 0.55f, 0.86f, 1.0f, 0.34f * pop, 0.55f, 0.86f, 1.0f, 0.0f };
            CGFloat locs[2] = { 0, 1 };
            CGGradientRef gr = CGGradientCreateWithColorComponents(cs, comps, locs, 2);
            CGContextDrawRadialGradient(c, gr, CGPointMake(0, 0), 0,
                                        CGPointMake(0, 0), 1.75f * u, 0);
            CGGradientRelease(gr);
            CGColorSpaceRelease(cs);
        }

        // 盾牌轮廓
        CGContextMoveToPoint(c, -0.64f * u, 0.50f * u);
        CGContextAddLineToPoint(c, 0.64f * u, 0.50f * u);
        CGContextAddQuadCurveToPoint(c, 0.60f * u, -0.22f * u, 0.0f, -0.90f * u);
        CGContextAddQuadCurveToPoint(c, -0.60f * u, -0.22f * u, -0.64f * u, 0.50f * u);
        CGContextClosePath(c);

        // 能量填充
        {
            CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
            CGFloat comps[8] = { 0.72f, 0.94f, 1.0f, 0.34f * pop,
                                 0.20f, 0.55f, 0.95f, 0.50f * pop };
            CGFloat locs[2] = { 0, 1 };
            CGGradientRef gr = CGGradientCreateWithColorComponents(cs, comps, locs, 2);
            CGContextSaveGState(c);
            CGContextClip(c);                       // 用当前盾牌路径裁剪后再上渐变
            CGContextDrawLinearGradient(c, gr, CGPointMake(0, 0.5f * u), CGPointMake(0, -0.9f * u), 0);
            CGContextRestoreGState(c);
            CGGradientRelease(gr);
            CGColorSpaceRelease(cs);
        }

        // 边框
        CGContextMoveToPoint(c, -0.64f * u, 0.50f * u);
        CGContextAddLineToPoint(c, 0.64f * u, 0.50f * u);
        CGContextAddQuadCurveToPoint(c, 0.60f * u, -0.22f * u, 0.0f, -0.90f * u);
        CGContextAddQuadCurveToPoint(c, -0.60f * u, -0.22f * u, -0.64f * u, 0.50f * u);
        CGContextClosePath(c);
        setStroke(c, 0.92f, 0.99f, 1.0f, 0.90f * pop * pulse);
        CGContextSetLineWidth(c, 3.0);
        CGContextStrokePath(c);

        // 内圈高光 + 中缝
        CGContextMoveToPoint(c, -0.46f * u, 0.40f * u);
        CGContextAddLineToPoint(c, 0.46f * u, 0.40f * u);
        CGContextAddQuadCurveToPoint(c, 0.42f * u, -0.18f * u, 0.0f, -0.70f * u);
        CGContextAddQuadCurveToPoint(c, -0.42f * u, -0.18f * u, -0.46f * u, 0.40f * u);
        CGContextClosePath(c);
        setStroke(c, 1.0f, 1.0f, 1.0f, 0.34f * pop);
        CGContextSetLineWidth(c, 1.4);
        CGContextStrokePath(c);
        setStroke(c, 1.0f, 1.0f, 1.0f, 0.28f * pop);
        CGContextSetLineWidth(c, 1.2);
        line(c, 0, 0.42f * u, 0, -0.62f * u);

        CGContextRestoreGState(c);

        // 挡下石头时的冲击波
        if (g.blockFlash > 0.01f) {
            float rr = (1.0f - g.blockFlash) * 1.7f + 0.75f;
            setStroke(c, 0.80f, 0.96f, 1.0f, g.blockFlash * 0.85f);
            CGContextSetLineWidth(c, 3.0);
            CGContextAddEllipseInRect(c, CGRectMake(xFor(g.x) - rr * ptm, yFor(g.alt) - rr * ptm,
                                                    rr * 2 * ptm, rr * 2 * ptm));
            CGContextStrokePath(c);
        }
    }

    // ---------- 粒子 ----------
    for (const auto &p : g.parts) {
        CGFloat y = yFor(p.alt);
        CGFloat x = xFor(p.x);
        float a = max(0.0f, p.life / p.maxLife);
        setFill(c, p.cr, p.cg, p.cb, a);
        circle(c, x, y, p.size * a + 0.6f);
    }

    // ---------- 拖入文件面板 ----------
    if (!g_fileName.empty()) {
        char buf[200];
        if (g_fileSize >= 0) snprintf(buf, sizeof(buf), "%s  ·  %lld 字节", g_fileName.c_str(), g_fileSize);
        else                 snprintf(buf, sizeof(buf), "%s  ·  打不开", g_fileName.c_str());

        if (!g_panelOpen) {
            // 收起：只剩一条小标签，点标签或按 C 重新展开
            CGFloat pw = 286, ph = 30, px = 24, py = playTop - 18 - ph;
            g_panelPillRect = CGRectMake(px, py, pw, ph);
            g_panelCloseRect = CGRectZero;
            setFill(c, 0.06f, 0.08f, 0.12f, 0.78f);
            roundRect(c, px, py, pw, ph, 15);
            CGContextFillPath(c);
            string pill = string("[文件] ") + buf + "  ·  按 C 展开";
            drawTextC(c, pill.c_str(), px + 14, py + 9, 12, 0.86f, 0.90f, 0.96f, 1, false, 0);
        } else {
            g_panelPillRect = CGRectZero;
            int total = (int)g_fileLines.size();
            int show = min(kFileMaxLines, total);
            CGFloat pw = 392, px = 24;
            CGFloat headH = 48, lineH = 17;
            CGFloat ph = headH + show * lineH + 26;
            CGFloat py = playTop - 18 - ph;

            setFill(c, 0.06f, 0.08f, 0.12f, 0.82f);
            roundRect(c, px, py, pw, ph, 14);
            CGContextFillPath(c);
            setStroke(c, 0.55f, 0.86f, 1.0f, 0.5f);
            CGContextSetLineWidth(c, 1.5);
            roundRect(c, px, py, pw, ph, 14);
            CGContextStrokePath(c);

            drawTextC(c, "已拖入文件", px + 16, py + ph - 27, 15, 1, 1, 1, 1, true, 0);
            drawTextC(c, buf, px + 16, py + ph - 45, 12, 0.72f, 0.80f, 0.92f, 1, false, 0);

            for (int i = 0; i < show; ++i) {
                string ln = utf8Prefix(g_fileLines[i], 30);
                if ((int)g_fileLines[i].size() > 30) ln += "…";
                if (ln.empty()) ln = " ";
                drawTextC(c, ln.c_str(), px + 16, py + ph - headH - (i + 1) * lineH + 5, 11,
                          0.86f, 0.90f, 0.96f, 0.95f, false, 0);
            }
            if (total > show) {
                char more[64];
                snprintf(more, sizeof(more), "… 其余 %d 行", total - show);
                drawTextC(c, more, px + 16, py + 20, 11, 0.62f, 0.70f, 0.82f, 1, false, 0);
            }
            drawTextC(c, "按 C 或点右上角 ✕ 收起", px + 16, py + 8, 11, 0.62f, 0.70f, 0.82f, 1, false, 0);

            // ✕ 关闭按钮（右上角）
            CGFloat cx = px + pw - 25, cy = py + ph - 25, cr = 11;
            g_panelCloseRect = CGRectMake(cx - cr, cy - cr, cr * 2, cr * 2);
            setStroke(c, 0.92f, 0.96f, 1.0f, 0.9f);
            CGContextSetLineWidth(c, 1.5);
            CGContextAddEllipseInRect(c, CGRectMake(cx - cr, cy - cr, cr * 2, cr * 2));
            CGContextStrokePath(c);
            line(c, cx - 5, cy - 5, cx + 5, cy + 5);
            line(c, cx + 5, cy - 5, cx - 5, cy + 5);
        }
    }

    // ---------- 底部信息栏 ----------
    {
        setFill(c, 0.06f, 0.08f, 0.12f, 0.96f);
        CGContextFillRect(c, CGRectMake(0, 0, W, HUD));
        setFill(c, 1, 1, 1, 0.09f);
        CGContextFillRect(c, CGRectMake(0, HUD - 1, W, 1));

        char buf[128];
        drawTextC(c, "高度", 26, 78, 13, 0.60f, 0.67f, 0.78f, 1, false, 0);
        snprintf(buf, sizeof(buf), "%.1f", g.alt);
        drawTextC(c, buf, 24, 38, 38, 1, 1, 1, 1, true, 0);
        CGFloat unitX = 24 + textWidth(buf, 38, true) + 8;
        snprintf(buf, sizeof(buf), "米 / %.0f 米", GOAL_M);
        drawTextC(c, buf, unitX, 44, 14, 0.62f, 0.69f, 0.80f, 1, false, 0);

        // 进度条
        CGFloat bx = 300, bw = 186, bh = 12, by = 46;
        setFill(c, 1, 1, 1, 0.12f);
        roundRect(c, bx, by, bw, bh, bh * 0.5f);
        CGContextFillPath(c);
        float prog = g.alt / GOAL_M;
        if (prog > 0.001f) {
            CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
            CGFloat comps[8] = { 0.20f, 0.62f, 1.0f, 1, 1.0f, 0.78f, 0.25f, 1 };
            CGFloat locs[2] = { 0, 1 };
            CGGradientRef gr = CGGradientCreateWithColorComponents(cs, comps, locs, 2);
            CGContextSaveGState(c);
            roundRect(c, bx, by, bw * prog, bh, bh * 0.5f);
            CGContextClip(c);
            CGContextDrawLinearGradient(c, gr, CGPointMake(bx, by), CGPointMake(bx + bw * prog, by), 0);
            CGContextRestoreGState(c);
            CGGradientRelease(gr);
            CGColorSpaceRelease(cs);
        }
        // 盾牌能量（D 格挡）
        drawTextC(c, "格挡", 500, 44, 12, 0.62f, 0.69f, 0.80f, 1, false, 0);
        {
            CGFloat sx = 534, sw = 116, shh = 11, sy = 46;
            setFill(c, 1, 1, 1, 0.12f);
            roundRect(c, sx, sy, sw, shh, shh * 0.5f);
            CGContextFillPath(c);
            float e = max(0.0f, min(1.0f, g.shieldE));
            if (e > 0.001f) {
                float er = (e > 0.35f) ? 0.42f : (e > 0.15f ? 1.0f : 1.0f);
                float eg = (e > 0.35f) ? 0.86f : (e > 0.15f ? 0.72f : 0.36f);
                float eb = (e > 0.35f) ? 1.00f : (e > 0.15f ? 0.30f : 0.32f);
                setFill(c, er, eg, eb, g.shieldOn ? 1.0f : 0.85f);
                roundRect(c, sx, sy, sw * e, shh, shh * 0.5f);
                CGContextFillPath(c);
            }
        }

        // 用时 / 最佳
        snprintf(buf, sizeof(buf), "用时 %.1f 秒", g.elapsed);
        drawTextC(c, buf, W - 26, 62, 18, 0.94f, 0.96f, 1.0f, 1, true, 2);
        if (g.best > 0) {
            snprintf(buf, sizeof(buf), "最佳 %.1f 秒", g.best);
            drawTextC(c, buf, W - 26, 36, 14, 0.64f, 0.71f, 0.82f, 1, false, 2);
        }

        // 操作提示
        drawTextC(c, "↑ 上升    ↓ 下降    ← 左拐    → 右拐    D 格挡    O 重新开始    = 退出",
                  26, 10, 12, 0.56f, 0.63f, 0.73f, 1, false, 0);
    }

    // ---------- 死亡 / 通关遮罩 ----------
    if (g.state == GS_DEAD) {
        float a = min(0.55f, g.deathT * 1.6f);
        setFill(c, 0.05f, 0.03f, 0.05f, a);
        CGContextFillRect(c, CGRectMake(0, playBottom, W, playTop - playBottom));

        setFill(c, 0.10f, 0.06f, 0.08f, min(0.80f, g.deathT * 2.2f));
        roundRect(c, W * 0.5f - 200, playTop * 0.60f, 400, 148, 20);
        CGContextFillPath(c);

        drawTextC(c, "撞上了！", W * 0.5f, playTop * 0.60f + 92, 42, 1.0f, 0.42f, 0.38f, 1, true, 1);
        char buf[128];
        snprintf(buf, sizeof(buf), "本局飞到 %.1f 米 · 用 %.1f 秒", g.alt, g.elapsed);
        drawTextC(c, buf, W * 0.5f, playTop * 0.60f + 56, 16, 0.82f, 0.86f, 0.92f, 1, false, 1);
        drawTextC(c, "按 O 重新开始  ·  按 = 退出", W * 0.5f, playTop * 0.60f + 22, 17,
                  1.0f, 0.88f, 0.45f, 1, true, 1);
    } else if (g.state == GS_WIN && g.deathT > 0.55f) {
        float wt = g.deathT - 0.55f;
        float a = min(0.5f, wt * 2.6f);
        setFill(c, 0.02f, 0.04f, 0.10f, a);
        CGContextFillRect(c, CGRectMake(0, playBottom, W, playTop - playBottom));

        setFill(c, 0.06f, 0.08f, 0.14f, min(0.86f, wt * 2.6f));
        roundRect(c, W * 0.5f - 210, playTop * 0.58f, 420, 168, 22);
        CGContextFillPath(c);

        drawTextC(c, "抵达 1000 米！", W * 0.5f, playTop * 0.58f + 108, 38, 1.0f, 0.82f, 0.30f, 1, true, 1);
        char buf[128];
        snprintf(buf, sizeof(buf), "C++创作中国人民飞 · 用时 %.1f 秒", g.elapsed);
        drawTextC(c, buf, W * 0.5f, playTop * 0.58f + 68, 17, 0.85f, 0.89f, 0.95f, 1, false, 1);
        if (g.newBest) {
            snprintf(buf, sizeof(buf), "新纪录！最佳 %.1f 秒", g.best);
            drawTextC(c, buf, W * 0.5f, playTop * 0.58f + 46, 16, 1.0f, 0.86f, 0.35f, 1, true, 1);
        }
        drawTextC(c, "按 O 再来一次  ·  按 = 退出", W * 0.5f, playTop * 0.58f + 22, 17,
                  0.70f, 0.86f, 1.0f, 1, true, 1);
    }
}

// ----------------------------- 窗口 -----------------------------
@interface GameView : NSView
@end

static Game g_game;
static Input g_input;
static double g_lastTime = 0;

@implementation GameView {
    NSTimer *_timer;
}
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)isOpaque { return YES; }
- (BOOL)isFlipped { return NO; }

- (void)start {
    _timer = [NSTimer timerWithTimeInterval:1.0 / 120.0 target:self selector:@selector(tick:) userInfo:nil repeats:YES];
    [[NSRunLoop currentRunLoop] addTimer:_timer forMode:NSRunLoopCommonModes];
    [self registerForDraggedTypes:@[NSPasteboardTypeFileURL]];   // 支持把文件拖进窗口
    g_lastTime = nowSeconds();
    audioWindStart();                              // 开局：飞行风声
}

- (void)tick:(NSTimer *)t {
    double now = nowSeconds();
    float dt = (float)(now - g_lastTime);
    g_lastTime = now;
    if (dt < 0) dt = 0;
    if (![NSApp isActive]) g_input = Input();   // 切到别的窗口时清掉按键状态，防止“粘键”
    update(g_game, g_input, dt);
    [self setNeedsDisplay:YES];
}

- (void)drawRect:(NSRect)dirty {
    CGContextRef c = [[NSGraphicsContext currentContext] CGContext];
    drawGame(c, g_game, nowSeconds());
}

- (void)keyDown:(NSEvent *)e {
    unsigned short kc = [e keyCode];
    NSString *s = [e charactersIgnoringModifiers];
    switch (kc) {
        case 126: g_input.up = true; return;
        case 125: g_input.down = true; return;
        case 123: g_input.left = true; return;
        case 124: g_input.right = true; return;
        case 2:   g_input.block = true; return;     // D 格挡
        default: break;
    }
    if (s.length > 0) {
        unichar ch = [s characterAtIndex:0];
        if (ch == '=' || ch == 27) { [NSApp terminate:nil]; return; }
        if (ch == 'c' || ch == 'C') { g_panelOpen = !g_panelOpen; return; }  // 收起 / 展开文件面板
        if (ch == 'o' || ch == 'O') {
            if (g_game.state != GS_PLAY) {
                resetRun(g_game);
                g_lastTime = nowSeconds();
            }
            return;
        }
    }
}

- (void)mouseDown:(NSEvent *)e {
    NSPoint p = [self convertPoint:[e locationInWindow] fromView:nil];
    if (!CGRectIsEmpty(g_panelCloseRect) && CGRectContainsPoint(g_panelCloseRect, p)) {
        g_panelOpen = false;          // 点 ✕ 收起面板
        return;
    }
    if (!CGRectIsEmpty(g_panelPillRect) && CGRectContainsPoint(g_panelPillRect, p)) {
        g_panelOpen = true;           // 点小标签重新展开
    }
}

- (void)keyUp:(NSEvent *)e {
    unsigned short kc = [e keyCode];
    switch (kc) {
        case 126: g_input.up = false; break;
        case 125: g_input.down = false; break;
        case 123: g_input.left = false; break;
        case 124: g_input.right = false; break;
        case 2:   g_input.block = false; break;
        default: break;
    }
}

// ----------------------------- 文件拖放（拖到窗口上打开）-----------------------------
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
    NSPasteboard *pb = [sender draggingPasteboard];
    if ([pb.types containsObject:NSPasteboardTypeFileURL]) return NSDragOperationCopy;
    return NSDragOperationNone;
}

- (NSDragOperation)draggingUpdated:(id<NSDraggingInfo>)sender {
    return NSDragOperationCopy;
}

- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    NSPasteboard *pb = [sender draggingPasteboard];
    NSArray *urls = [pb readObjectsForClasses:@[NSURL.class] options:nil];
    for (NSURL *u in urls) {
        if (u.isFileURL) { loadOpenedFile(u.path.UTF8String); return YES; }
    }
    NSString *first = [pb stringForType:NSPasteboardTypeFileURL];   // 兼容旧版粘贴板
    if (first) { loadOpenedFile(first.UTF8String); return YES; }
    return NO;
}

- (void)dealloc { [_timer invalidate]; }
@end

@interface AppDelegate : NSObject <NSApplicationDelegate>
@end
@implementation AppDelegate
- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)s { return YES; }

// 把文件拖到 App 图标上 / 用“打开方式”启动时，系统回调这里
- (BOOL)application:(NSApplication *)sender openFile:(NSString *)filename {
    loadOpenedFile(filename.UTF8String);
    return YES;
}

- (void)application:(NSApplication *)sender openFiles:(NSArray<NSString *> *)filenames {
    for (NSString *f in filenames) loadOpenedFile(f.UTF8String);
}
@end

// ----------------------------- 自动试玩（用于验证关卡可通关 / 出图）-----------------------------
static Input autoPilot(Game &g) {
    Input in;
    in.up = true;
    float ww = worldWidth();
    float bestX = g.x, bestScore = -1e9f;
    for (float cand = 1.0f; cand <= ww - 1.0f; cand += 0.3f) {
        float score = 0;
        for (const auto &o : g.obs) {
            float da = o.alt - g.alt;                  // 障碍比自己高多少
            if (da < -2.0f || da > 30.0f) continue;
            float tArrive = (da - 0.0f) / max(2.0f, g.vy - o.va);   // 大约多久后相遇
            float ox = o.x + o.vx * tArrive;                 // 预测那时的横向位置
            float danger = o.r + 1.6f;
            float dx = fabsf(ox - cand);
            if (dx < danger) {
                float near = 1.0f - da / 32.0f;              // 越近越危险
                score -= (danger - dx) * near * near * 26.0f;
            }
        }
        score -= fabsf(cand - g.x) * 0.35f;
        if (score > bestScore) { bestScore = score; bestX = cand; }
    }
    float d = bestX - g.x;
    if (d > 0.25f) in.right = true;
    else if (d < -0.25f) in.left = true;

    // 石头快到身上就举盾
    for (const auto &rk : g.rocks) {
        float dx = rk.x - g.x, dy = rk.alt - g.alt;
        if (dx * dx + dy * dy < 3.2f * 3.2f) { in.block = true; break; }
    }
    // 白鸽头槌冲过来也举盾（盾能把它撞碎）
    for (const auto &o : g.obs) {
        if (o.type != 2 || o.gstate < GS_NOTICE) continue;
        float dx = o.x - g.x, dy = o.alt - g.alt;
        if (dx * dx + dy * dy < 3.6f * 3.6f && g.shieldE > 0.12f) { in.block = true; break; }
    }

    // 正上方实在躲不开就往下掉，用高度换时间
    bool blocked = false;
    for (const auto &o : g.obs) {
        float da = o.alt - g.alt;
        if (da > 0.5f && da < 5.0f && fabsf(o.x - g.x) < o.r + 1.2f) blocked = true;
    }
    if (blocked && fabsf(d) < 2.5f) { in.down = true; in.up = false; }
    return in;
}

// ----------------------------- 截图模式 -----------------------------
static bool savePNG(const char *path, CGImageRef img) {
    NSURL *url = [NSURL fileURLWithPath:[NSString stringWithUTF8String:path]];
    CGImageDestinationRef dst = CGImageDestinationCreateWithURL((__bridge CFURLRef)url, CFSTR("public.png"), 1, NULL);
    if (!dst) return false;
    CGImageDestinationAddImage(dst, img, NULL);
    bool ok = CGImageDestinationFinalize(dst);
    CFRelease(dst);
    return ok;
}

static int runShot(const char *path, float seconds, int mode) {   // mode: 0=定时 1=死亡 2=通关
    g_recordPersist = false;                          // 截图自检：不写真实记录
    g_audioOn = false;                                // 截图自检：静音
    [NSApplication sharedApplication];

    if (const char *demoFile = getenv("RF_SHOT_FILE")) loadOpenedFile(demoFile);  // 截图演示用：载入指定文件
    if (const char *po = getenv("RF_PANEL")) g_panelOpen = (atoi(po) != 0);        // 截图演示用：0=收起 1=展开

    Game g;
    g.x = worldWidth() * 0.5f;
    const float dt = 1.0f / 60.0f;
    float t = 0;
    for (int i = 0; i < 60 * 400; ++i) {
        Input in = (mode == 0 || mode == 1) ? Input() : autoPilot(g);
        if (mode == 4) in.block = true;                   // 截图：一直举盾
        if (mode == 5) {                                   // 截图：石头贴近时才举盾
            in.block = false;
            for (const auto &rk : g.rocks) {
                float dx = rk.x - g.x, dy = rk.alt - g.alt;
                if (dx * dx + dy * dy < 4.5f * 4.5f) in.block = true;
            }
        }
        if (mode == 0 || mode == 1) {
            in.up = true;
            in.left = ((int)(t / 1.15f) % 2 == 0);
            in.right = !in.left;
        }
        update(g, in, dt);
        t += dt;
        if (mode == 4 && in.block) in.block = true;
        if (mode == 1) {
            if (g.state == GS_DEAD && g.deathT > 0.35f) break;
        } else if (mode == 4) {
            if (t >= seconds) break;
        } else if (mode == 5) {
            bool near = false;
            for (const auto &rk : g.rocks) {
                float dx = rk.x - g.x, dy = rk.alt - g.alt;
                float d = sqrtf(dx * dx + dy * dy);
                if (d > 1.2f && d < 4.0f) near = true;
            }
            if (near && g.shieldPop > 0.9f) break;
        } else if (mode == 3) {
            if (t >= seconds) break;
        } else if (mode == 2) {
            if (g.state == GS_WIN && g.deathT > 1.8f) break;
        } else if (t >= seconds) break;
    }

    const int S = 2;   // 2 倍分辨率
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(NULL, (size_t)C_W * S, (size_t)C_H * S, 8, 0, cs,
                                             kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Host);
    CGContextScaleCTM(ctx, S, S);
    NSGraphicsContext *gc = [NSGraphicsContext graphicsContextWithCGContext:ctx flipped:NO];
    [NSGraphicsContext setCurrentContext:gc];

    drawGame(ctx, g, t);
    CGImageRef img = CGBitmapContextCreateImage(ctx);
    bool ok = savePNG(path, img);
    CGImageRelease(img);
    CGContextRelease(ctx);
    CGColorSpaceRelease(cs);
    printf("%s  (alt=%.1f state=%d)\n", ok ? "已保存" : "保存失败", g.alt, (int)g.state);
    return ok ? 0 : 1;
}

// ----------------------------- 入口 -----------------------------
int main(int argc, char **argv) {
    for (int i = 1; i < argc; ++i) {
        string a = argv[i];
        if (a == "--audio-check") {                       // 自检：校验三段合成音频可解码
            audioEnsure();
            printf("风声 时长 %.2f 秒  循环=%ld | 撞死 时长 %.2f 秒 | 通关 时长 %.2f 秒\n",
                   g_windPlayer.duration, (long)g_windPlayer.numberOfLoops,
                   g_deathPlayer.duration, g_winPlayer.duration);
            return (g_windPlayer && g_deathPlayer && g_winPlayer) ? 0 : 2;
        }
        if (a == "--shot" && i + 2 < argc) {
            float sec = (float)atof(argv[i + 2]);
            return runShot(argv[i + 1], sec, 0);
        }
        if (a == "--shot-death" && i + 1 < argc) {
            return runShot(argv[i + 1], 0, 1);
        }
        if (a == "--shot-win" && i + 1 < argc) {
            return runShot(argv[i + 1], 0, 2);
        }
        if (a == "--shot-shield" && i + 2 < argc) {
            return runShot(argv[i + 1], (float)atof(argv[i + 2]), 4);
        }
        if (a == "--shot-block" && i + 1 < argc) {
            return runShot(argv[i + 1], 0, 5);
        }
        if (a == "--shot-auto" && i + 2 < argc) {
            return runShot(argv[i + 1], (float)atof(argv[i + 2]), 3);
        }
        if (a == "--auto") {
            g_recordPersist = false;                  // 自动试玩：不写真实记录
            g_audioOn = false;                        // 自动试玩：静音
            Game g;
            g.x = worldWidth() * 0.5f;
            const float dt = 1.0f / 60.0f;
            int frames = 0;
            while (frames < 60 * 300) {
                update(g, autoPilot(g), dt);
                frames++;
                if (g.state != GS_PLAY) break;
            }
            printf("自动试玩结果: %s  高度 %.1f 米  用时 %.1f 秒 | 白鸽 出现%d 撞碎%d 撞死%d\n",
                   g.state == GS_WIN ? "通关" : "撞死", g.alt, g.elapsed,
                   g.geeseSeen, g.geeseKilled, g.deathByGoose);
            return g.state == GS_WIN ? 0 : 2;
        }
        if (a == "-h" || a == "--help") {
            printf("C++创作中国人民飞（窗口版）\n"
                   "  ↑ 上升   ↓ 下降   ← 左拐   → 右拐   D 格挡   = 退出   O 重新开始\n"
                   "  把 .md/.txt 文件拖进窗口（或拖到 App 图标上）即可打开查看\n"
                   "命令行参数：\n"
                   "  --shot <a.png> <秒>   无窗口渲染某一时刻的画面\n"
                   "  --shot-death <a.png>  无窗口渲染“撞死瞬间”的画面\n"
                   "  --shot-win <a.png>    无窗口渲染“通关瞬间”的画面\n"
                   "  --shot-auto <a.png> <秒>  自动驾驶到某时刻的画面\n"
                   "  --shot-block <a.png>   石头逼近时举盾的画面\n"
                   "  --auto                自动试玩跑一局，验证能不能通关\n");
            return 0;
        }
    }

    // 命令行直接跟一个文件路径：等价于把文件拖到软件上打开
    for (int i = 1; i < argc; ++i) {
        string a = argv[i];
        if (a.empty() || a[0] == '-') continue;
        if (isRegularFile(a.c_str())) loadOpenedFile(a.c_str());
    }

    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];

        NSMenu *menubar = [[NSMenu alloc] init];
        NSMenuItem *appItem = [[NSMenuItem alloc] init];
        [menubar addItem:appItem];
        [NSApp setMainMenu:menubar];
        NSMenu *appMenu = [[NSMenu alloc] init];
        [appMenu addItemWithTitle:@"退出 C++创作中国人民飞" action:@selector(terminate:) keyEquivalent:@"q"];
        [appItem setSubmenu:appMenu];

        AppDelegate *delegate = [[AppDelegate alloc] init];
        [NSApp setDelegate:delegate];

        NSRect frame = NSMakeRect(0, 0, C_W, C_H);
        NSWindow *win = [[NSWindow alloc] initWithContentRect:frame
                                                    styleMask:(NSWindowStyleMaskTitled |
                                                               NSWindowStyleMaskClosable |
                                                               NSWindowStyleMaskMiniaturizable)
                                                      backing:NSBackingStoreBuffered
                                                        defer:NO];
        [win setTitle:@"C++创作中国人民飞"];
        [win setReleasedWhenClosed:NO];

        GameView *view = [[GameView alloc] initWithFrame:frame];
        [win setContentView:view];
        [win center];
        [win makeFirstResponder:view];
        [win makeKeyAndOrderFront:nil];
        [NSApp activateIgnoringOtherApps:YES];
        [view start];

        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            fprintf(stderr, "DBG visible=%d active=%d frame=%.0f,%.0f %.0fx%.0f occl=%d\n",
                    (int)[win isVisible], (int)[NSApp isActive],
                    [win frame].origin.x, [win frame].origin.y,
                    [win frame].size.width, [win frame].size.height,
                    (int)[win occlusionState]);
        });
        [NSApp run];
    }
    return 0;
}