#pragma once
#include <stdbool.h>
#include <stdint.h>

// 主线程持有。面板收起只改变可见性，不释放正在运行或待分享的任务。
typedef enum { DYIdle, DYOptions, DYRunning, DYReady, DYFailed, DYSharing } DYPhase;
typedef struct {
    DYPhase phase;
    bool visible;
    uint64_t generation;
} DYFlow;

typedef enum {
    DYOpen, DYClose, DYStart, DYSuccess, DYError, DYShare, DYShareRejected,
    DYFinishShare, DYDiscard, DYExpired, DYReset
} DYEvent;

// 无效事件既不改代次，也不提交 UI 或清理别的任务。
static inline bool DYApply(DYFlow *s, DYEvent event, uint64_t owner) {
    if (owner != s->generation) return false;
    switch (event) {
        case DYOpen:
            if (s->visible || s->phase == DYSharing) return false;
            if (s->phase == DYIdle) s->phase = DYOptions;
            s->visible = true;
            break;
        case DYClose:
            if (!s->visible || s->phase == DYSharing) return false;
            if (s->phase == DYOptions || s->phase == DYFailed) s->phase = DYIdle;
            s->visible = false;
            break;
        case DYStart:
            if (!s->visible || s->phase != DYOptions) return false;
            s->phase = DYRunning;
            s->generation++;
            break;
        case DYSuccess: case DYError:
            if (s->phase != DYRunning) return false;
            s->phase = event == DYSuccess ? DYReady : DYFailed;
            break;
        case DYShare:
            if (!s->visible || s->phase != DYReady) return false;
            s->phase = DYSharing;
            s->visible = false;
            s->generation++;
            break;
        case DYShareRejected:
            if (s->phase != DYSharing) return false;
            s->phase = DYReady;
            s->visible = true;
            break;
        case DYFinishShare:
            if (s->phase != DYSharing) return false;
            s->phase = DYIdle;
            s->generation++;
            break;
        case DYExpired:
            if (!s->visible || s->phase != DYReady) return false;
            s->phase = DYFailed;
            s->generation++;
            break;
        case DYDiscard:
            if (!s->visible || s->phase != DYReady) return false;
            s->phase = DYIdle;
            s->visible = false;
            s->generation++;
            break;
        case DYReset:
            s->phase = DYIdle;
            s->visible = false;
            s->generation++;
            break;
        default: return false;
    }
    return true;
}

// 每阶段单独计数；无分母时给出不定进度，不能让界面编造总百分比。
typedef enum { DYPreparing, DYWriting, DYPackaging, DYVerifying } DYStage;
typedef struct {
    DYStage stage;
    uint64_t done, total;
    double time;
} DYMeter;

static inline bool DYAcceptMeter(DYMeter *last, DYMeter now) {
    if (now.stage < last->stage || now.stage > DYVerifying || now.done > now.total) return false;
    if (last->stage == now.stage) {
        if (now.total == last->total && now.done == last->done) return false;
        if (last->total && (now.total != last->total || now.done < last->done)) return false;
        if (last->total && now.done < now.total && now.time - last->time < 0.10) return false;
    }
    *last = now;
    return true;
}
