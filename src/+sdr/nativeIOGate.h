// Project-owned optional serialization of public IIO calls. No vendor hooks.
#pragma once
#include <array>
#include <chrono>
#include <condition_variable>
#include <cstdint>
#include <mutex>
#include <utility>

class NativeIOGate {
    using Clock=std::chrono::steady_clock;
public:
    enum Kind { RX=0,TX=1,Monitor=2 };
    struct Statistics {
        bool enabled=false;
        std::array<uint64_t,3> calls{{0,0,0}};
        std::array<double,3> waitSeconds{{0,0,0}},callSeconds{{0,0,0}};
        double maxWaitSeconds=0;
        uint64_t waiting=0,cancelledWaiters=0,maxActive=0;
    };
    class Lease {
        NativeIOGate* owner=nullptr;
        Kind kind=RX;
        Clock::time_point started;
        bool allowed=false;
        friend class NativeIOGate;
        Lease(NativeIOGate* p,Kind k,bool ok):owner(p),kind(k),started(Clock::now()),allowed(ok){}
    public:
        Lease(const Lease&)=delete;
        Lease& operator=(const Lease&)=delete;
        Lease(Lease&& other) noexcept:owner(other.owner),kind(other.kind),started(other.started),allowed(other.allowed){other.owner=nullptr;}
        ~Lease(){release();}
        explicit operator bool() const {return allowed;}
        void release(){if(owner){auto p=owner;owner=nullptr;p->finish(kind,started);}}
    };
    // Configure only before starting worker threads.
    void configure(bool value){enabled=value;stats.enabled=value;}
    Lease enter(Kind kind){
        if(!enabled)return Lease(nullptr,kind,true);
        const auto began=Clock::now();
        std::unique_lock<std::mutex> lock(mutex);
        if(closed)return Lease(nullptr,kind,false);
        const uint64_t ticket=next++;
        ++stats.waiting;
        changed.wait(lock,[&]{return closed || ticket==serving;});
        --stats.waiting;
        if(closed){++stats.cancelledWaiters;return Lease(nullptr,kind,false);}
        const double waited=std::chrono::duration<double>(Clock::now()-began).count();
        ++stats.calls[kind];stats.waitSeconds[kind]+=waited;
        if(waited>stats.maxWaitSeconds)stats.maxWaitSeconds=waited;
        ++active;if(active>stats.maxActive)stats.maxActive=active;
        return Lease(this,kind,true);
    }
    // Wake queued callers without acquiring the currently active I/O lease.
    // The caller must cancel/wake the active I/O separately when appropriate.
    void close(){if(!enabled)return;{std::lock_guard<std::mutex> lock(mutex);closed=true;}changed.notify_all();}
    Statistics snapshot(){std::lock_guard<std::mutex> lock(mutex);return stats;}
private:
    bool enabled=false,closed=false;
    uint64_t next=0,serving=0,active=0;
    std::mutex mutex;
    std::condition_variable changed;
    Statistics stats;
    void finish(Kind kind,Clock::time_point began){
        {std::lock_guard<std::mutex> lock(mutex);
            stats.callSeconds[kind]+=std::chrono::duration<double>(Clock::now()-began).count();
            --active;++serving;
        }
        changed.notify_all();
    }
};
