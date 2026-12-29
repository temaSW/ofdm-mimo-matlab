// Native bounded Pluto transport. No MATLAB API calls from worker threads.
#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0A00
#endif
#include "mex.h"
#include <iio.h>
#include <algorithm>
#include <array>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <deque>
#include <memory>
#include <limits>
#include <mutex>
#include <stdexcept>
#include <string>
#include <thread>
#include <vector>
#include <cstdio>
#include "nativeIOGate.h"
#ifdef _WIN32
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <tlhelp32.h>
#endif
using Clock = std::chrono::steady_clock;
static double seconds(Clock::time_point t) { return std::chrono::duration<double>(Clock::now()-t).count(); }
static void require(bool ok,const std::string& s) { if(!ok) throw std::runtime_error(s); }
static double number(const mxArray* s,const char* key) {
    const mxArray* a=mxGetField(s,0,key); require(a && mxIsDouble(a) && !mxIsComplex(a) && !mxIsSparse(a) && mxGetNumberOfElements(a)==1,key);
    double v=mxGetScalar(a); require(std::isfinite(v),key); return v;
}
static std::string stringValue(const mxArray* a) {
    require(a && mxIsChar(a),"Expected character vector"); char* s=mxArrayToString(a);
    require(s!=nullptr,"String allocation failed"); std::string r(s); mxFree(s); return r;
}
static std::string textField(const mxArray* s,const char* key) {return stringValue(mxGetField(s,0,key));}
static std::vector<double> values(const mxArray* s,const char* key,const std::vector<double>& fallback={}) {
    auto a=mxGetField(s,0,key);if(!a)return fallback;
    require(mxIsDouble(a) && !mxIsComplex(a) && !mxIsSparse(a) && mxGetNumberOfDimensions(a)==2
        && (mxGetM(a)==1 || mxGetN(a)==1) && mxGetNumberOfElements(a)>0,std::string("Invalid vector: ")+key);
    auto p=mxGetPr(a);std::vector<double> v(p,p+mxGetNumberOfElements(a));
    for(auto x:v)require(std::isfinite(x),std::string("Nonfinite ")+key);return v;
}
static std::vector<int> channelIDs(const mxArray* cfg,const char* key) {
    auto v=values(cfg,key,{1});require(v.size()<=2,std::string("Too many ")+key);std::vector<int> ids;
    for(auto x:v){require((x==1 || x==2) && std::find(ids.begin(),ids.end(),int(x))==ids.end(),std::string("Invalid/duplicate ")+key);ids.push_back(int(x));}return ids;
}
static std::vector<double> expanded(const mxArray* cfg,const char* key,size_t n,double fallback) {
    auto v=values(cfg,key,{fallback});if(v.size()==1)v.resize(n,v.front());require(v.size()==n,std::string("Channel count mismatch: ")+key);return v;
}
static std::vector<std::string> ports(const mxArray* cfg,const char* plural,const char* singular,size_t n) {
    std::vector<std::string> result;auto a=mxGetField(cfg,0,plural);
    if(!a)a=mxGetField(cfg,0,singular);if(!a)return result;
    if(mxIsChar(a))result.push_back(stringValue(a));
    else {require(mxIsCell(a),"RF ports must be characters or cellstr");for(size_t k=0;k<mxGetNumberOfElements(a);++k)result.push_back(stringValue(mxGetCell(a,k)));}
    if(result.size()==1)result.resize(n,result.front());require(result.size()==n,"RF port count mismatch");
    for(auto& p:result)require(p==result.front(),"AD9361 RF port selection is shared per direction");return result;
}
struct Layout {
    size_t stride=0;std::vector<size_t> offsets;
    void validate(size_t channels) const {
        require(stride>=4*channels && stride<=256 && stride%2==0 && offsets.size()==2*channels,"Invalid scan stride/count");
        auto sorted=offsets;std::sort(sorted.begin(),sorted.end());
        for(size_t k=0;k<sorted.size();++k)require(sorted[k]%2==0 && sorted[k]+2<=stride && (!k || sorted[k]>sorted[k-1]),"Invalid/overlapping scan offsets");
    }
};
static Layout mockLayout(const mxArray* cfg,const char* strideName,const char* offsetsName,size_t channels) {
    Layout layout;layout.stride=4*channels;for(size_t k=0;k<2*channels;++k)layout.offsets.push_back(2*k);
    if(mxGetField(cfg,0,strideName)){auto v=number(cfg,strideName);require(v>=0 && v<=256 && std::fmod(v,1)==0,"Invalid mock stride");layout.stride=size_t(v);}
    if(mxGetField(cfg,0,offsetsName)){layout.offsets.clear();for(auto v:values(cfg,offsetsName)){require(v>=0 && v<=254 && std::fmod(v,1)==0,"Invalid mock offset");layout.offsets.push_back(size_t(v));}}
    layout.validate(channels);return layout;
}
static void scatter(char* raw,size_t samples,const std::vector<int16_t>& iq,const Layout& layout) {
    const size_t words=layout.offsets.size();require(iq.size()==samples*words,"Scan scatter size mismatch");
    std::memset(raw,0,samples*layout.stride);
    for(size_t n=0;n<samples;++n)for(size_t c=0;c<words;++c)std::memcpy(raw+n*layout.stride+layout.offsets[c],&iq[n*words+c],2);
}
static std::vector<int16_t> gather(const char* raw,size_t samples,const Layout& layout,bool rx) {
    const size_t words=layout.offsets.size();std::vector<int16_t> iq(samples*words);
    for(size_t n=0;n<samples;++n)for(size_t c=0;c<words;++c){int16_t v;std::memcpy(&v,raw+n*layout.stride+layout.offsets[c],2);
        iq[n*words+c]=rx?static_cast<int16_t>((static_cast<uint16_t>(v)&0x0fff)^0x0800)-2048:v;}
    return iq;
}
struct Block { std::vector<int16_t> iq; uint64_t index=0; double elapsed=0,readSeconds=0;
    bool overflowAvailable=false,overflow=false; };
struct FaultEvent {
    bool valid=false,stopBeforeCall=false,txIdle=true;
    std::string operation,message;
    long long returnCode=0,actualBytes=0,expectedBytes=0;
    double elapsedSeconds=0,callSeconds=0;
    uint64_t rxBlockIndex=0,txSubmission=0;
    size_t rxQueueDepth=0,txQueueDepth=0;
    std::vector<double> nearRailCounts,railCounts,blockRMS,blockPeak;
};
struct RuntimeIdentity {
    std::string libraryVersion,libraryPath,usbLibraryPath,usbVersion;
    std::string contextVersion;
};
#ifdef _WIN32
static std::string loadedModulePath(HMODULE module) {
    wchar_t path[32768]={0};
    if(!module || !GetModuleFileNameW(module,path,sizeof(path)/sizeof(path[0])))return "";
    int count=WideCharToMultiByte(CP_UTF8,0,path,-1,nullptr,0,nullptr,nullptr);
    if(count<=0)return "";std::vector<char> utf8(count);
    WideCharToMultiByte(CP_UTF8,0,path,-1,utf8.data(),count,nullptr,nullptr);return utf8.data();
}
#endif
static RuntimeIdentity runtimeIdentity(iio_context* context) {
    RuntimeIdentity r;unsigned major=0,minor=0;char tag[9]={0};
    iio_library_get_version(&major,&minor,tag);
    r.libraryVersion=std::to_string(major)+"."+std::to_string(minor)+" "+tag;
#ifdef _WIN32
    HMODULE iioModule=nullptr;
    GetModuleHandleExA(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS|GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
        reinterpret_cast<LPCSTR>(&iio_library_get_version),&iioModule);
    r.libraryPath=loadedModulePath(iioModule);
    struct USBVersion { uint16_t major,minor,micro,nano;const char* rc;const char* describe; };
    using GetUSBVersion=const USBVersion* (__cdecl*)();
    auto module=GetModuleHandleA("libusb-1.0.dll");r.usbLibraryPath=loadedModulePath(module);
    auto getVersion=module?reinterpret_cast<GetUSBVersion>(GetProcAddress(module,"libusb_get_version")):nullptr;
    if(getVersion){auto v=getVersion();if(v)r.usbVersion=std::to_string(v->major)+"."+std::to_string(v->minor)+"."+std::to_string(v->micro)+"."+std::to_string(v->nano);}
#endif
    if(context && iio_context_get_version(context,&major,&minor,tag)==0)
        r.contextVersion=std::to_string(major)+"."+std::to_string(minor)+" "+tag;
    return r;
}
// SerializedIO is opt-in; the default retains concurrent RX/TX operation.
#ifdef _WIN32
// Track only the single worker born during synchronous USB context creation.
// Do not boost MATLAB pools or guess when creation is ambiguous.
// Scope placement to one native session. Keep both SMT siblings together.
struct RadioCores {
    DWORD_PTR phy=0,usb=0,previous=0;
    HANDLE caller=nullptr;
    DWORD phyTid=0;
    std::atomic<DWORD> rxTid{0},txTid{0},monitorTid{0};
    std::vector<ULONG> prior,compute,io;
    bool changed=false;
    void configure(size_t role){
        HANDLE proc=GetCurrentProcess();
        DWORD_PTR allowed=0,system=0;
        require(GetActiveProcessorGroupCount()==1 && GetProcessAffinityMask(proc,&allowed,&system)
            && allowed==system,"USB placement requires unrestricted single-group topology");
        ULONG bytes=0;
        GetSystemCpuSetInformation(nullptr,0,&bytes,proc,0);
        require(bytes>0,"CPU set topology unavailable");
        std::vector<unsigned char> data(bytes);
        require(GetSystemCpuSetInformation(reinterpret_cast<PSYSTEM_CPU_SET_INFORMATION>(data.data()),
            bytes,&bytes,proc,0)!=0,"Cannot query CPU sets");
        DWORD_PTR cores[64]={};
        ULONG ids[64]={};
        for(ULONG off=0;off<bytes;){
            auto p=reinterpret_cast<PSYSTEM_CPU_SET_INFORMATION>(data.data()+off);
            require(p->Size && p->Size<=bytes-off,"Invalid CPU set topology");
            off+=p->Size;
            if(p->Type!=CpuSetInformation)continue;
            auto &c=p->CpuSet;
            require(!c.Group && c.LogicalProcessorIndex<64 && c.CoreIndex<64,"Unsupported CPU group");
            ids[c.LogicalProcessorIndex]=c.Id;
            cores[c.CoreIndex]|=DWORD_PTR(1)<<c.LogicalProcessorIndex;
        }
        std::vector<DWORD_PTR> physical;
        for(auto mask:cores)if(mask)physical.push_back(mask);
        require(physical.size()>=6,"USB placement requires six physical cores");
        auto count=physical.size()-3;
        usb=physical[count+role-1];
        for(size_t i=0;i<count;++i)phy|=physical[i];
        require((allowed&(phy|usb))==(phy|usb),"Requested CPU masks unavailable");
        for(unsigned i=0;i<64;i++){
            if(phy&(DWORD_PTR(1)<<i))compute.push_back(ids[i]);
            if(usb&(DWORD_PTR(1)<<i))io.push_back(ids[i]);
        }
        ULONG n=0;prior.resize(64);
        require(GetProcessDefaultCpuSets(proc,prior.data(),64,&n)!=0,"Cannot save CPU sets");
        prior.resize(n);
        phyTid=GetCurrentThreadId();
        caller=OpenThread(THREAD_SET_INFORMATION|THREAD_QUERY_INFORMATION,FALSE,phyTid);
        require(caller!=nullptr,"Cannot open PHY thread");
        require(SetProcessDefaultCpuSets(proc,compute.data(),ULONG(compute.size()))!=0,"Cannot set PHY pool");
        changed=true;
        previous=SetThreadAffinityMask(caller,phy);
        require(previous!=0,"Cannot bind PHY thread");
    }
    bool bind(HANDLE h)const{
        return !usb || (h && SetThreadSelectedCpuSets(h,io.data(),ULONG(io.size()))
            && SetThreadAffinityMask(h,usb)!=0);
    }
    void restore(){
        if(previous){SetThreadAffinityMask(caller,previous);previous=0;}
        if(caller){CloseHandle(caller);caller=nullptr;}
        if(changed){
            SetProcessDefaultCpuSets(GetCurrentProcess(),prior.empty()?nullptr:prior.data(),ULONG(prior.size()));
            changed=false;
        }
    }
    ~RadioCores(){restore();}
};
struct USBWorker {
    HANDLE handle=nullptr;
    DWORD id=0;
    int original=0, applied=0;
    bool boosted=false;
    static std::vector<DWORD> threads(){
        std::vector<DWORD> ids;
        HANDLE snap=CreateToolhelp32Snapshot(TH32CS_SNAPTHREAD,0);
        if(snap==INVALID_HANDLE_VALUE)return ids;
        THREADENTRY32 item={};item.dwSize=sizeof(item);
        if(Thread32First(snap,&item))do{
            if(item.th32OwnerProcessID==GetCurrentProcessId())ids.push_back(item.th32ThreadID);
            item.dwSize=sizeof(item);
        }while(Thread32Next(snap,&item));
        CloseHandle(snap);
        return ids;
    }
    void boost(const std::vector<DWORD>& before, int target){
        if(before.empty())return;
        DWORD candidate=0;
        for(auto tid:threads()){
            if(std::find(before.begin(),before.end(),tid)!=before.end())continue;
            if(candidate)return;
            candidate=tid;
        }
        if(!candidate)return;
        handle=OpenThread(THREAD_QUERY_INFORMATION|THREAD_SET_INFORMATION,FALSE,candidate);
        if(!handle || GetProcessIdOfThread(handle)!=GetCurrentProcessId())return;
        id=candidate;
        original=GetThreadPriority(handle);
        if(original==THREAD_PRIORITY_NORMAL || original==THREAD_PRIORITY_ABOVE_NORMAL){
            if(original<target)boosted=SetThreadPriority(handle,target)!=0;
            applied=GetThreadPriority(handle);
        }
    }
    ~USBWorker(){
        if(handle){
            if(boosted)SetThreadPriority(handle,original);
            CloseHandle(handle);
        }
    }
};
#endif
static double txTick() {
#ifdef _WIN32
    LARGE_INTEGER qpc;
    if(QueryPerformanceCounter(&qpc))return double(qpc.QuadPart);
#endif
    return std::numeric_limits<double>::quiet_NaN();
}
// Single producer. Only the MEX thread reads the rows, after joining TX.
// Retain the tail even if the device runs faster than the nominal block rate.
struct TXPushTrace {
    static constexpr const char* columns[]={
        "PushIndex","Submission","Idle","DispatchTick","BeginTick","EndTick","ReturnBytes","Stopping"
    };
    using Row=std::array<double,sizeof(columns)/sizeof(*columns)>;
    std::vector<Row> rows;
    size_t count=0,first=0,dropped=0;
    void configure(double blocks) {
        const size_t limit=16777216/sizeof(Row);
        rows.resize(std::min(limit,static_cast<size_t>(std::ceil(blocks))+64));
    }
    void record(uint64_t index,const Block& b,bool idle,double dispatch,double begin,
                double end,double bytes,bool stopping) {
        rows[(first+count)%rows.size()]={double(index),double(b.index),double(idle),
            dispatch,begin,end,bytes,double(stopping)};
        if(count<rows.size())++count;
        else {first=(first+1)%rows.size();++dropped;}
    }
};
// One row per host attempt, including a rejected block (Submission == 0).
// The producer and TX worker order enqueue and selection under the same mutex.
struct TXEnqueueTrace {
    static constexpr const char* columns[]={
        "Sequence","Block","Submission","HostTick","BeginTick","LockRequestTick",
        "LockTick","CommitTick","EndTick","DepthBefore","DepthAfter","LastSelectedPush","ThreadID"
    };
    using Row=std::array<double,sizeof(columns)/sizeof(*columns)>;
    std::vector<Row> rows;
    size_t count=0,first=0,dropped=0;
    uint64_t lastSelectedPush=0;
    void record(Row row) {
        rows[(first+count)%rows.size()]=row;
        if(count<rows.size())++count;
        else {first=(first+1)%rows.size();++dropped;}
    }
};
struct TXGapTrace {
    static constexpr const char* columns[]={
        "PushIndex","Submission","Idle","EndSeconds","EndTick","GapSeconds","HostSeconds",
        "MutexWaitSeconds","PrepareSeconds","CallSeconds","PushSeconds","CPUSeconds","CPUCycles"
    };
    using Row=std::array<double,sizeof(columns)/sizeof(*columns)>;
    std::vector<Row> rows;
    size_t count=0,dropped=0;
    double threshold=0,mutexWait=0,threadID=0,frequencyHz=0;
    struct CPU {
        double ticks=std::numeric_limits<double>::quiet_NaN(),cycles=ticks;
    } previousCPU;

    void configure(double limit,double duration) {
        // Gaps cannot overlap. Only the last push can finish past the deadline.
        require(limit>0,"TxGapThresholdSeconds must be positive");
        const double capacity=std::ceil(duration/limit)+1;
        require(capacity*sizeof(Row)<=16777216,"TX gap trace exceeds 16 MiB");
        threshold=limit;
        rows.resize(static_cast<size_t>(capacity));
    }
    void begin() {
#ifdef _WIN32
        threadID=GetCurrentThreadId();
        LARGE_INTEGER hz;
        if(QueryPerformanceFrequency(&hz))frequencyHz=double(hz.QuadPart);
#endif
    }
    std::unique_lock<std::mutex> lock(std::mutex& m) {
        if(!threshold)return std::unique_lock<std::mutex>(m);
        auto start=Clock::now();
        std::unique_lock<std::mutex> guard(m);
        mutexWait+=seconds(start);
        return guard;
    }
    void complete(uint64_t index,const Block& b,bool idle,double end,double gap,
                  double host,double prepare,double call,double push) {
        CPU cpu;
        const double tick=txTick();
#ifdef _WIN32
        FILETIME created,exited,kernel,user;
        auto thread=GetCurrentThread();
        if(GetThreadTimes(thread,&created,&exited,&kernel,&user)){
            auto ticks=[](FILETIME t){return (uint64_t(t.dwHighDateTime)<<32)|t.dwLowDateTime;};
            cpu.ticks=double(ticks(kernel)+ticks(user));
        }
        // Windows thread times are coarse. Keep the cycle delta in its own units.
        ULONG64 cycles;
        if(QueryThreadCycleTime(thread,&cycles))cpu.cycles=double(cycles);
#endif
        if(index>1 && gap>=threshold){
            if(count<rows.size())rows[count++]={double(index),double(b.index),double(idle),
                end,tick,gap,host,mutexWait,prepare,call,push,
                (cpu.ticks-previousCPU.ticks)*1e-7,cpu.cycles-previousCPU.cycles};
            else ++dropped;
        }
        previousCPU=cpu;
        // Level accounting and completion locks below belong to the next gap.
        mutexWait=0;
    }
};
struct Session {
#ifdef _WIN32
    USBWorker usbWorker;
    std::atomic<int> rxPriority{0},txPriority{0};
    RadioCores placement;
#endif
    NativeIOGate ioGate;
    bool serializedIO=false;
    bool prioritizeUSB=false;
    iio_context* ctx=nullptr; iio_buffer* rxBuffer=nullptr; iio_buffer* txBuffer=nullptr;
    iio_channel *ri=nullptr,*rq=nullptr,*ti=nullptr,*tq=nullptr;
    std::vector<iio_channel*> rxScan,txScan,rxPhy,txPhy;
    std::vector<int> rxChannels{1},txChannels{1};
    std::vector<double> peaks,rxGains,txGains,maxClippedChannels,maxRailChannels,rxPower,rxPeaks,txPower,txPeaks,mockRxGains;
    bool sustainedRailClipping=false;
    bool observeRailClipping=false;
    double railFractionLimit=0.001,railWindowSeconds=0.5,severeRailFractionLimit=0.01;
    size_t railBlocksToStop=3;uint64_t railWindowBlocks=0;
    std::vector<std::vector<uint64_t>> railHotIndices;
    std::vector<double> lastClippedChannels,lastRailChannels;
    std::vector<uint64_t> nearRailWarningBlocks,railWarningBlocks,railHotBlocks,maxRailHotBlocks;
    uint64_t txLevelSamples=0;
    struct TXTiming {
        double maxHost=0,maxCall=0,maxGap=0,gapAt=0,lastUnderflowPoll=0;
        bool boosted=false;
    } timing;
    TXGapTrace txTrace;
    TXPushTrace pushTrace;
    TXEnqueueTrace enqueueTrace;
    std::vector<std::string> rxPorts,txPorts;Layout rxLayout,txLayout;
    iio_device *rxDevice=nullptr,*txDevice=nullptr;
    std::thread rxThread,txThread,monitorThread; std::atomic<bool> stopping{false};
    std::mutex mutex; std::deque<Block> rxQueue,txQueue;
    bool diagnosticEnabled=false;
    size_t diagnosticRingBlocks=0,diagnosticRequestedRingBlocks=8,diagnosticMaxIQBytes=1048576;
    std::deque<Block> diagnosticRX;std::vector<int16_t> failedTXRawIQ;
    FaultEvent fault;RuntimeIdentity runtime;
    uint64_t currentTXSubmission=0;bool currentTXIdle=true;
    // Optional host permits fence native submissions, not antenna timestamps.
    bool txPermitMode=false,txPermitOpen=false;
    uint64_t txPermitGeneration=0,txPermitTarget=0,txPermitBlocks=0,txPermitZeroPushes=0;
    size_t txPermitMaxBlocks=1;
    std::string mockFaultOperation;size_t mockFaultAfterBlocks=0;long long mockFaultReturnCode=0;
    uint64_t mockTXCalls=0,mockRXCalls=0;
    size_t blockSamples=0,rxCapacity=0,txCapacity=0;
    size_t rxBlockLimit=0,rxKernelBuffers=4,txKernelBuffers=4; bool lowLatencyMode=false,cyclic=false,profileConfigured=false,finalProfileVerified=false;
    bool finalRxOverflow=false,finalTxUnderflow=false,finalRxFlagAvailable=false,finalTxFlagAvailable=false;
    bool firEnabled=false; int firFactor=1; std::string firReadback;
    std::vector<int16_t> cyclicIQ;
    double rate=0,peak=0,maxSeconds=0; bool mock=false,rxEnabled=false,txEnabled=false;
    std::atomic<uint64_t> reads{0};uint64_t pushes=0,dropped=0,rejected=0,idle=0,queued=0,completed=0;
    size_t maxRxDepth=0,maxTxDepth=0; double rxIOSeconds=0,txIOSeconds=0,maxClipped=0,maxRail=0;
    bool rxFlags=false,txFlags=false; uint64_t flagPolls=0,rxOverflowIntervals=0,txUnderflowIntervals=0;
    bool firstRxOverflow=false,firstTxUnderflow=false,initialRxOverflow=false,initialTxUnderflow=false;
    bool txPrimingRequired=false,txPrimingUnderflow=false,txPrimingFlagAvailable=false;
    std::atomic<bool> txPrimed{false};uint64_t txPrimedBlocks=0;double txPrimingSeconds=0;
    double rxRate=std::numeric_limits<double>::quiet_NaN(),txRate=rxRate;
    double rxFrequency=rxRate,txFrequency=rxRate,rxGain=rxRate,txGain=rxRate,rxBandwidth=rxRate,txBandwidth=rxRate;
    std::string error,serial,uri,firmware,model,rxGainSource; Clock::time_point started=Clock::now();
    // Call only while holding mutex. A successful zero-push run proves native
    // ring progress under the selected backend; RF tail is qualified separately.
    bool txPermitDrainedLocked() const {
        return txPermitMode && !txPermitOpen && !stopping && error.empty()
            && seconds(started)<maxSeconds && txQueue.empty() && currentTXIdle
            && completed>=txPermitTarget && txPermitZeroPushes>=txKernelBuffers+2;
    }
    ~Session() { stop(); }
    void cancel() { stopping=true; ioGate.close(); if(txBuffer) iio_buffer_cancel(txBuffer); if(rxBuffer) iio_buffer_cancel(rxBuffer); }
    void stop() {
        // Normal stop lets bounded (2 s timeout) in-flight transfers finish.
        // Cancelling a healthy libiio 0.21 USB buffer also cancels its CLOSE reply.
        // Error paths still call cancel() immediately before joining here.
        stopping=true;
        ioGate.close();
        if(txThread.joinable()) txThread.join(); if(rxThread.joinable()) rxThread.join();
        if(monitorThread.joinable()) monitorThread.join();
        if(ctx && profileConfigured) {
            finalRxFlagAvailable=rxEnabled && flags(rxDevice,4,false,finalRxOverflow);
            finalTxFlagAvailable=txEnabled && flags(txDevice,1,false,finalTxUnderflow);
            auto phy=iio_context_find_device(ctx,"ad9361-phy");
            auto r=rxPhy.empty()?nullptr:rxPhy.front();
            auto t=txPhy.empty()?nullptr:txPhy.front();
            auto rlo=phy?iio_device_find_channel(phy,"altvoltage0",true):nullptr;
            auto tlo=phy?iio_device_find_channel(phy,"altvoltage1",true):nullptr;
            auto matches=[](iio_channel* c,const char* key,double expected,double tolerance) {
                long long value=0;return c && iio_channel_attr_read_longlong(c,key,&value)>=0 && std::abs(value-expected)<=tolerance;
            };
            auto matchesPort=[](iio_channel* c,const std::string& expected){
                char value[128]={0};if(iio_channel_attr_read(c,"rf_port_select",value,sizeof(value)-1)<0)return false;
                std::string actual(value);while(!actual.empty() && (actual.back()=='\n' || actual.back()=='\r'))actual.pop_back();return actual==expected;
            };
            finalProfileVerified=matches(r,"sampling_frequency",rxRate,1) && matches(t,"sampling_frequency",txRate,1)
                && matches(r,"rf_bandwidth",rxBandwidth,0) && matches(t,"rf_bandwidth",txBandwidth,0)
                && matches(rlo,"frequency",rxFrequency,5) && matches(tlo,"frequency",txFrequency,5)
                && matches(r,"filter_fir_en",firEnabled?1:0,0) && matches(t,"filter_fir_en",firEnabled?1:0,0);
            for(size_t c=0;c<rxPhy.size();++c){
                finalProfileVerified=finalProfileVerified && matches(rxPhy[c],"sampling_frequency",rxRate,1)
                    && matches(rxPhy[c],"rf_bandwidth",rxBandwidth,0);
                if(rxGainSource=="Manual"){double v=0;finalProfileVerified=finalProfileVerified && iio_channel_attr_read_double(rxPhy[c],"hardwaregain",&v)>=0 && std::abs(v-rxGains[c])<=0.25;}
                if(!rxPorts.empty())finalProfileVerified=finalProfileVerified && matchesPort(rxPhy[c],rxPorts[c]);
            }
            for(size_t c=0;c<txPhy.size();++c){double v=0;
                finalProfileVerified=finalProfileVerified && matches(txPhy[c],"sampling_frequency",txRate,1)
                    && matches(txPhy[c],"rf_bandwidth",txBandwidth,0)
                    && iio_channel_attr_read_double(txPhy[c],"hardwaregain",&v)>=0 && std::abs(v-txGains[c])<=0.25;
                if(!txPorts.empty())finalProfileVerified=finalProfileVerified && matchesPort(txPhy[c],txPorts[c]);
            }
            if(firEnabled) {
                char value[256]={0};int rn=0,rd=0,tn=0,td=0;
                finalProfileVerified=finalProfileVerified && iio_device_attr_read(phy,"filter_fir_config",value,sizeof(value)-1)>=0
                    && std::sscanf(value,"FIR Rx: %d,%d Tx: %d,%d",&rn,&rd,&tn,&td)==4
                    && rn==128 && tn==128 && rd==firFactor && td==firFactor;
            }
            if(!finalProfileVerified){std::lock_guard<std::mutex> g(mutex);failLocked("profile.readback","RF/Fs/FIR profile changed during native I/O");}
        }
        if(txBuffer){iio_buffer_destroy(txBuffer);txBuffer=nullptr;}
        if(rxBuffer){iio_buffer_destroy(rxBuffer);rxBuffer=nullptr;}
        for(auto c:txScan)iio_channel_disable(c);for(auto c:rxScan)iio_channel_disable(c);
        txScan.clear();rxScan.clear();txPhy.clear();rxPhy.clear();
        ti=tq=ri=rq=nullptr; if(ctx){iio_context_destroy(ctx);ctx=nullptr;}
#ifdef _WIN32
        placement.restore();
#endif
    }
    bool failLocked(const std::string& operation,const std::string& message,long long actual=0,
            long long expected=0,double callSeconds=0,bool stopBefore=false,const Block* tx=nullptr) {
        if(!error.empty())return false;
        error=message;fault.valid=true;fault.operation=operation;fault.message=message;
        fault.actualBytes=actual;fault.returnCode=actual<0?actual:0;fault.expectedBytes=expected;
        fault.elapsedSeconds=seconds(started);fault.callSeconds=callSeconds;fault.stopBeforeCall=stopBefore;
        fault.rxBlockIndex=reads;fault.txSubmission=currentTXSubmission;fault.txIdle=currentTXIdle;
        fault.rxQueueDepth=rxQueue.size();fault.txQueueDepth=txQueue.size();
        if(diagnosticEnabled && tx)failedTXRawIQ=tx->iq;
        return true;
    }
    void fail(const std::string& message,const std::string& operation="exception",long long actual=0,
            long long expected=0,double callSeconds=0,bool stopBefore=false,const Block* tx=nullptr) {
        {std::lock_guard<std::mutex> g(mutex);failLocked(operation,message,actual,expected,callSeconds,stopBefore,tx);}
        cancel();
    }
    bool transferValid(const char* operation,long long actual,long long expected,double callSeconds,
            bool stopBefore=false,const Block* tx=nullptr) {
        if(stopping && actual<0)return false;
        if(actual==expected)return true;
        std::string message=std::string(operation==std::string("rx.refill")?"RX refill":"TX push")+
            " returned incomplete block or error: "+std::to_string(actual);
        fail(message,operation,actual,expected,callSeconds,stopBefore,tx);return false;
    }
    void measureTx(const std::vector<int16_t>& iq,size_t samples){
        std::vector<double> power(txChannels.size(),0),peakValue(txChannels.size(),0);
        for(size_t n=0;n<samples;++n)for(size_t c=0;c<txChannels.size();++c){
            double magnitude=std::hypot(double(iq[2*(n*txChannels.size()+c)]),double(iq[2*(n*txChannels.size()+c)+1]))/32767.0;
            power[c]+=magnitude*magnitude;peakValue[c]=std::max(peakValue[c],magnitude);
        }
        auto g=txTrace.lock(mutex);txLevelSamples+=samples;
        for(size_t c=0;c<txChannels.size();++c){txPower[c]+=power[c];txPeaks[c]=std::max(txPeaks[c],peakValue[c]);}
    }
    void retain(Block&& b) {
        const size_t channels=rxChannels.size();
        require(b.iq.size()==2*blockSamples*channels,"RX block channel size mismatch");
        std::vector<double> clip(channels,0),rail(channels,0),power(channels,0),peakValue(channels,0);
        for(size_t n=0;n<blockSamples;++n)for(size_t c=0;c<channels;++c){
            int a=b.iq[2*(n*channels+c)],q=b.iq[2*(n*channels+c)+1];
            clip[c]+=std::abs(a)>=2008 || std::abs(q)>=2008;
            rail[c]+=a<=-2048 || a>=2047 || q<=-2048 || q>=2047;
            double magnitude=std::hypot(double(a),double(q))/2048.0;
            power[c]+=magnitude*magnitude;peakValue[c]=std::max(peakValue[c],magnitude);
        }
        double fraction=0,railFraction=0;bool clippingStop=false,severeRailStop=false;
        const char* clippingMessage="RX clipping exceeded 0.1 percent; transport stopped";
        {std::lock_guard<std::mutex> g(mutex);
            b.index=++reads; b.elapsed=seconds(started); rxIOSeconds+=b.readSeconds;
            for(size_t c=0;c<channels;++c){
                clip[c]/=blockSamples;rail[c]/=blockSamples;fraction=std::max(fraction,clip[c]);railFraction=std::max(railFraction,rail[c]);
                maxClippedChannels[c]=std::max(maxClippedChannels[c],clip[c]);maxRailChannels[c]=std::max(maxRailChannels[c],rail[c]);
                lastClippedChannels[c]=clip[c];lastRailChannels[c]=rail[c];
                nearRailWarningBlocks[c]+=clip[c]>0.001;
                railWarningBlocks[c]+=rail[c]>railFractionLimit;
                if(sustainedRailClipping){
                    auto& hot=railHotIndices[c];
                    size_t expired=0;
                    while(expired<hot.size() && b.index-hot[expired]>=railWindowBlocks)++expired;
                    hot.erase(hot.begin(),hot.begin()+expired);
                    if(rail[c]>railFractionLimit && hot.size()<railBlocksToStop)hot.push_back(b.index);
                    railHotBlocks[c]=hot.size();maxRailHotBlocks[c]=std::max(maxRailHotBlocks[c],railHotBlocks[c]);
                    if(rail[c]>severeRailFractionLimit){
                        clippingStop=true;severeRailStop=true;clippingMessage="RX ADC clipping: severe rail saturation; transport stopped";
                    }else if(hot.size()>=railBlocksToStop && !severeRailStop){
                        clippingStop=true;clippingMessage="RX ADC clipping: repeated rail saturation in sample window; transport stopped";
                    }
                }
                rxPower[c]+=power[c];rxPeaks[c]=std::max(rxPeaks[c],peakValue[c]);
            }
            maxClipped=std::max(maxClipped,fraction); maxRail=std::max(maxRail,railFraction);
            if(diagnosticEnabled && !fault.valid){
                if(diagnosticRX.size()==diagnosticRingBlocks)diagnosticRX.pop_front();
                diagnosticRX.push_back(b);
            }
            if(!sustainedRailClipping)clippingStop=fraction>0.001;
            if(observeRailClipping)clippingStop=false;
            if(clippingStop && failLocked("rx.clipping",clippingMessage)){
                fault.nearRailCounts=clip;fault.railCounts=rail;fault.blockRMS=power;fault.blockPeak=peakValue;
                for(size_t c=0;c<channels;++c){fault.nearRailCounts[c]*=blockSamples;fault.railCounts[c]*=blockSamples;fault.blockRMS[c]=std::sqrt(power[c]/blockSamples);}
            }
            if(rxQueue.size()==rxCapacity){rxQueue.pop_front();++dropped;}
            rxQueue.push_back(std::move(b)); maxRxDepth=std::max(maxRxDepth,rxQueue.size());
        }
        if(clippingStop)cancel();
    }
    bool flags(iio_device* device,unsigned mask,bool clear,bool& seen) {
        if(!device)return false;
        uint32_t value=0;
        if(iio_device_reg_read(device,0x80000088,&value)<0) return false;
        seen=(value&mask)!=0;
        return !clear || value==0 || iio_device_reg_write(device,0x80000088,value)==0;
    }
    bool bindWorker(int kind){
#ifdef _WIN32
        // Only session-owned I/O threads. No change to process priority or CPU sets.
        if(prioritizeUSB && kind<2){
            HANDLE thread=GetCurrentThread();
            if(!SetThreadPriority(thread,THREAD_PRIORITY_HIGHEST) ||
                    GetThreadPriority(thread)!=THREAD_PRIORITY_HIGHEST){
                fail("Cannot set USB stream thread priority");return false;
            }
            (kind==0?rxPriority:txPriority).store(THREAD_PRIORITY_HIGHEST);
            if(kind==1){std::lock_guard<std::mutex> g(mutex);timing.boosted=true;}
        }
        if(placement.usb){
            if(!placement.bind(GetCurrentThread())){
                fail("Cannot bind USB I/O thread");return false;
            }
            auto tid=GetCurrentThreadId();
            if(kind==0)placement.rxTid=tid;
            else if(kind==1)placement.txTid=tid;
            else placement.monitorTid=tid;
        }
#endif
        return true;
    }
    void monitorLoop() {
        if(!bindWorker(2))return;
        double next=1;
        while(!stopping && seconds(started)<maxSeconds) {
            if(seconds(started)<next){std::this_thread::sleep_for(std::chrono::milliseconds(10));continue;}
            bool overflow=false,underflow=false;
            auto lease=ioGate.enter(NativeIOGate::Monitor);
            if(!lease || stopping)break;
            bool rok=!rxEnabled || flags(rxDevice,4,true,overflow);
            bool tok=!txEnabled || flags(txDevice,1,true,underflow);
            lease.release();
            {std::lock_guard<std::mutex> g(mutex);rxFlags=rxFlags&&rok;txFlags=txFlags&&tok;
                if(flagPolls==0){firstRxOverflow=overflow;firstTxUnderflow=underflow;}
                if(underflow) timing.lastUnderflowPoll=seconds(started);
                ++flagPolls;rxOverflowIntervals+=overflow;txUnderflowIntervals+=underflow;
            }
            next+=1;
        }
    }
    void rxLoop() {
        if(!bindWorker(0))return;
        try { while(!stopping && seconds(started)<maxSeconds) {
            auto lease=ioGate.enter(NativeIOGate::RX);
            if(!lease || stopping)break;
            bool stopBefore=stopping;auto t=Clock::now(); auto bytes=iio_buffer_refill(rxBuffer);
            lease.release();
            if(!transferValid("rx.refill",bytes,blockSamples*rxLayout.stride,seconds(t),stopBefore))break;
            Block b;b.readSeconds=seconds(t);
            b.iq=gather(static_cast<char*>(iio_buffer_start(rxBuffer)),blockSamples,rxLayout,true);
            if(cyclic)b.overflowAvailable=flags(rxDevice,4,false,b.overflow);
            retain(std::move(b));
            if(rxBlockLimit && reads>=rxBlockLimit)break;
        }} catch(const std::exception& e){fail(e.what());}
    }
    void txLoop() {
        if(!bindWorker(1))return;
        try {
#ifdef _WIN32
            if(!prioritizeUSB && lowLatencyMode && !mock && (txPermitMode || txKernelBuffers==8)){
                bool ok=SetThreadPriority(GetCurrentThread(),THREAD_PRIORITY_ABOVE_NORMAL)!=0;
                std::lock_guard<std::mutex> g(mutex);timing.boosted=ok;
            }
#endif
            const bool trace=txTrace.threshold>0;
            if(trace)txTrace.begin();
            std::vector<int16_t> zeros(2*blockSamples*txChannels.size(),0);
            std::vector<char> mockTX(mock && rxEnabled ? blockSamples*txLayout.stride : 0);
            auto next=Clock::now(),previous=next;size_t phase=0; while(!stopping && seconds(started)<maxSeconds) {
            Block b; bool hasData=false;
            if(cyclic) {
                b.iq.resize(2*blockSamples*txChannels.size());
                for(size_t k=0;k<b.iq.size();++k){b.iq[k]=cyclicIQ[phase];phase=(phase+1)%cyclicIQ.size();}
                hasData=true;
            } else {auto g=txTrace.lock(mutex);
                if(!txQueue.empty()){b=std::move(txQueue.front());txQueue.pop_front();hasData=true;
                    if(txPermitMode)txPermitZeroPushes=0;}
                else ++idle;
                if(!enqueueTrace.rows.empty())enqueueTrace.lastSelectedPush=pushes+1;
            }
            const double dispatch=trace?txTick():0;
            if(!hasData) b.iq.swap(zeros);
            {auto g=txTrace.lock(mutex);currentTXSubmission=b.index;currentTXIdle=!hasData;}
            double prepareSeconds=0,pushSeconds=0;
            bool stopBefore=stopping;auto t=Clock::now(),call=t;
            if(!mock || rxEnabled){
                auto dst=mock ? mockTX.data() : static_cast<char*>(iio_buffer_start(txBuffer));
                if(hasData)scatter(dst,blockSamples,b.iq,txLayout);
                else std::memset(dst,0,blockSamples*txLayout.stride);
                if(trace)prepareSeconds=seconds(t);
            }
            if(mock){
                auto lease=ioGate.enter(NativeIOGate::TX);
                if(!lease || stopping)break;
                next+=std::chrono::duration_cast<Clock::duration>(std::chrono::duration<double>(blockSamples/rate));
                if(trace)call=Clock::now();
                const double begin=trace?txTick():0;
                std::this_thread::sleep_until(next);
                const double end=trace?txTick():0;
                if(trace)pushSeconds=seconds(call);
                lease.release();
                const bool interrupted=stopping;
                const bool inject=mockFaultOperation=="tx.push" && mockTXCalls+1==mockFaultAfterBlocks;
                if(trace)pushTrace.record(pushes+1,b,!hasData,dispatch,begin,end,
                    interrupted?std::numeric_limits<double>::quiet_NaN():
                    (inject?double(mockFaultReturnCode):double(blockSamples*txLayout.stride)),interrupted);
                if(interrupted)break;
                ++mockTXCalls;
                if(inject &&
                        !transferValid("tx.push",mockFaultReturnCode,blockSamples*txLayout.stride,seconds(t),stopBefore,&b))break;
                if(rxEnabled){
                    ++mockRXCalls;
                    if(mockFaultOperation=="rx.refill" && mockRXCalls==mockFaultAfterBlocks &&
                            !transferValid("rx.refill",mockFaultReturnCode,blockSamples*rxLayout.stride,seconds(t),stopBefore))break;
                    std::vector<char> rxRaw(blockSamples*rxLayout.stride);
                    auto transmitted=gather(mockTX.data(),blockSamples,txLayout,false);
                    Block r;r.iq.assign(2*blockSamples*rxChannels.size(),0);
                    if(txEnabled)for(size_t rc=0;rc<rxChannels.size();++rc){
                        auto found=std::find(txChannels.begin(),txChannels.end(),rxChannels[rc]);if(found==txChannels.end())continue;
                        size_t tc=static_cast<size_t>(found-txChannels.begin());
                        for(size_t n=0;n<blockSamples;++n)for(size_t q=0;q<2;++q){
                            double v=std::round(std::round(transmitted[2*(n*txChannels.size()+tc)+q]/16.0)*mockRxGains[rc]);
                            r.iq[2*(n*rxChannels.size()+rc)+q]=static_cast<int16_t>(std::max(-2048.0,std::min(2047.0,v)));
                        }
                    }
                    scatter(rxRaw.data(),blockSamples,r.iq,rxLayout);r.iq=gather(rxRaw.data(),blockSamples,rxLayout,true);
                    r.readSeconds=seconds(t);retain(std::move(r));
                }
            } else {
                auto lease=ioGate.enter(NativeIOGate::TX);
                if(!lease || stopping)break;
                if(serializedIO){t=Clock::now();stopBefore=stopping;}
                call=Clock::now();
                const double begin=trace?txTick():0;
                auto bytes=iio_buffer_push(txBuffer);
                const double end=trace?txTick():0;
                if(trace)pushSeconds=seconds(call);
                // A cancelled push may exit transferValid without publishing a fault or a gap.
                if(trace)pushTrace.record(pushes+1,b,!hasData,dispatch,begin,end,double(bytes),stopping);
                lease.release();
                if(!transferValid("tx.push",bytes,blockSamples*txLayout.stride,seconds(t),stopBefore,&b))break;
            }
            auto done=Clock::now();
            const double gap=std::chrono::duration<double>(done-previous).count();
            const double host=std::chrono::duration<double>(call-previous).count();
            const double callSeconds=std::chrono::duration<double>(done-call).count();
            if(trace)txTrace.complete(pushes+1,b,!hasData,std::chrono::duration<double>(done-started).count(),
                gap,host,prepareSeconds,callSeconds,pushSeconds);
            if(txEnabled && hasData)measureTx(b.iq,blockSamples);
            if(!hasData)b.iq.swap(zeros);
            bool finishPriming=false;
            {auto g=txTrace.lock(mutex);if(!cyclic){
                    // Idle zeros contribute samples but no energy or peak.
                    if(txEnabled && !hasData)txLevelSamples+=blockSamples;
                    if(pushes){
                        if(gap>timing.maxGap){timing.maxGap=gap;timing.gapAt=std::chrono::duration<double>(done-started).count();}
                        timing.maxHost=std::max(timing.maxHost,host);
                    }
                    timing.maxCall=std::max(timing.maxCall,callSeconds);
                    previous=done;
                    ++pushes;if(hasData)++completed;
                    if(txPermitMode){
                        if(hasData)txPermitZeroPushes=0;
                        else if(!txPermitOpen && txQueue.empty() && completed>=txPermitTarget)++txPermitZeroPushes;
                    }
                }txIOSeconds+=seconds(t);
                // Completion is published with the idle flag under the same lock.
                currentTXIdle=true;
                finishPriming=txPrimingRequired && !txPrimed.load() && pushes>=txKernelBuffers;}
            if(finishPriming){
                // start() has not returned: every submitted block is idle zero.
                // Preserve startup flags separately before runtime monitoring.
                auto lease=ioGate.enter(NativeIOGate::Monitor);
                if(!lease || stopping)break;
                bool seen=false;bool available=flags(txDevice,1,true,seen);lease.release();
                {auto g=txTrace.lock(mutex);txPrimingUnderflow=seen;
                    txPrimingFlagAvailable=available;txFlags=txFlags&&available;
                    txPrimedBlocks=pushes;txPrimingSeconds=seconds(started);}
                txPrimed.store(true,std::memory_order_release);
            }
            if(cyclic && rxBlockLimit && reads>=rxBlockLimit)break;
        }} catch(const std::exception& e){fail(e.what());}
    }
};
static std::unique_ptr<Session> session;
static void shutdown(){ if(session){session->stop();session.reset();mexUnlock();} }
static iio_channel* channel(iio_device* d,const char* name,bool output) {
    auto c=iio_device_find_channel(d,name,output);require(c!=nullptr,std::string("Missing channel ")+name);return c;
}
static void writeInteger(iio_channel* c,const char* a,long long v){require(iio_channel_attr_write_longlong(c,a,v)>=0,std::string("Cannot set ")+a);}
static void writeDouble(iio_channel* c,const char* a,double v){require(iio_channel_attr_write_double(c,a,v)>=0,std::string("Cannot set ")+a);}
static double verifyInteger(iio_channel* c,const char* a,double expected,double tolerance=1){long long v=0;require(iio_channel_attr_read_longlong(c,a,&v)>=0 && std::abs(v-expected)<=tolerance,std::string("Readback mismatch: ")+a);return static_cast<double>(v);}
static double verifyDouble(iio_channel* c,const char* a,double expected){double v=0;require(iio_channel_attr_read_double(c,a,&v)>=0 && std::abs(v-expected)<=0.25,std::string("Readback mismatch: ")+a);return v;}
static double readDouble(iio_channel* c,const char* a){double v=0;require(iio_channel_attr_read_double(c,a,&v)>=0 && std::isfinite(v),std::string("Cannot read ")+a);return v;}
static std::string verifyText(iio_channel* c,const char* a,const std::string& expected){
    char value[128]={0};auto count=iio_channel_attr_read(c,a,value,sizeof(value)-1);
    require(count>=0,std::string("Cannot read ")+a);std::string result(value);
    while(!result.empty() && (result.back()=='\n' || result.back()=='\r'))result.pop_back();
    require(result==expected,std::string("Readback mismatch: ")+a);return result;
}
static std::string readText(iio_channel* c,const char* a){
    char value[128]={0};require(iio_channel_attr_read(c,a,value,sizeof(value)-1)>=0,std::string("Cannot read ")+a);std::string result(value);
    while(!result.empty() && (result.back()=='\n' || result.back()=='\r'))result.pop_back();return result;
}
static size_t countField(const mxArray* cfg,const char* name,size_t low,size_t high) {
    double v=number(cfg,name);require(v>=low && v<=high && std::fmod(v,1)==0,std::string("Invalid count: ")+name);return static_cast<size_t>(v);
}
static void validateScanFormat(iio_channel* c,bool rx) {
    auto f=iio_channel_get_data_format(c);
    require(iio_channel_is_scan_element(c) && f && f->bits==(rx?12U:16U) && f->length==16 && f->shift==0
        && f->is_signed && !f->is_be && f->repeat==1,"Unexpected signed little-endian scan format");
}
static Layout bufferLayout(iio_buffer* buffer,const std::vector<iio_channel*>& channels) {
    auto step=iio_buffer_step(buffer);require(step>0,"Invalid IIO buffer stride");Layout l;l.stride=static_cast<size_t>(step);
    auto base=static_cast<char*>(iio_buffer_start(buffer));auto end=static_cast<char*>(iio_buffer_end(buffer));
    require(end>=base && static_cast<size_t>(end-base)>=l.stride,"Invalid IIO buffer bounds");
    for(auto c:channels){auto p=static_cast<char*>(iio_buffer_first(buffer,c));require(p>=base && p+2<=end,"IIO scan pointer outside buffer");l.offsets.push_back(static_cast<size_t>(p-base));}
    l.validate(channels.size()/2);return l;
}
static std::vector<int16_t> convertInput(const mxArray* a,size_t samples,const std::vector<double>& peaks) {
    require(mxIsDouble(a) && !mxIsSparse(a) && mxGetNumberOfDimensions(a)==2 && mxGetM(a)==samples && mxGetN(a)==peaks.size(),"TX block size/type mismatch");
    std::vector<int16_t> out(2*samples*peaks.size());auto re=mxGetPr(a),im=mxGetPi(a);
    for(size_t c=0;c<peaks.size();++c)for(size_t n=0;n<samples;++n){size_t k=n+c*samples;double r=re[k],q=im?im[k]:0;
        require(std::isfinite(r)&&std::isfinite(q)&&std::hypot(r,q)<=peaks[c]+1e-12,"TX peak/nonfinite guard");
        out[2*(n*peaks.size()+c)]=static_cast<int16_t>(std::round(r*32767));out[2*(n*peaks.size()+c)+1]=static_cast<int16_t>(std::round(q*32767));}
    return out;
}
static void start(const mxArray* cfg,const mxArray* period=nullptr) {
    require(!session,"Transport already active"); auto s=std::make_unique<Session>();
    require(mxIsStruct(cfg) && mxGetNumberOfElements(cfg)==1,"Configuration must be a scalar struct");
#ifdef _WIN32
    if(mxGetField(cfg,0,"USBPlacementRole"))
        s->placement.configure(countField(cfg,"USBPlacementRole",1,3));
#endif
    if(mxGetField(cfg,0,"SerializedIO")) {
        double value=number(cfg,"SerializedIO");require(value==0 || value==1,"SerializedIO must be zero or one");
        s->serializedIO=value==1;
    }
    s->ioGate.configure(s->serializedIO);
    if(mxGetField(cfg,0,"LowLatencyMode")) {
        double mode=number(cfg,"LowLatencyMode");require(mode==0 || mode==1,"LowLatencyMode must be zero or one");s->lowLatencyMode=mode==1;
    }
    if(s->lowLatencyMode){s->txKernelBuffers=1;s->rxKernelBuffers=2;}
    s->blockSamples=countField(cfg,"BlockSamples",4096,1048576);s->rate=number(cfg,"SampleRateHz");
    require((s->lowLatencyMode && s->blockSamples==4096) || (!s->lowLatencyMode && s->blockSamples>=8192),
        "4096-sample blocks require explicit LowLatencyMode=1; legacy blocks start at 8192");
    s->maxSeconds=number(cfg,"MaxSeconds");
    s->rxCapacity=countField(cfg,"RxCapacity",1,64);s->txCapacity=countField(cfg,"TxCapacity",1,16);
    double mock=number(cfg,"Mock");require(mock==0 || mock==1,"Mock must be zero or one");s->mock=mock!=0;
    if(mxGetField(cfg,0,"ChannelSchemaVersion"))require(number(cfg,"ChannelSchemaVersion")==2,"Unsupported channel schema version");
    s->txChannels=channelIDs(cfg,"TxChannels");s->rxChannels=channelIDs(cfg,"RxChannels");
    require(mxGetField(cfg,0,"PeakAmplitude")!=nullptr,"Explicit PeakAmplitude is required");
    require(s->mock || (mxGetField(cfg,0,"TxGainDb") && mxGetField(cfg,0,"RxGainDb")),"Explicit TX and RX gains are required for hardware");
    s->peaks=expanded(cfg,"PeakAmplitude",s->txChannels.size(),0.8);s->peak=*std::max_element(s->peaks.begin(),s->peaks.end());
    for(auto peak:s->peaks)require(peak>0 && peak<=0.8,"Invalid per-channel peak");
    s->txGains=expanded(cfg,"TxGainDb",s->txChannels.size(),-50);
    s->rxGains=expanded(cfg,"RxGainDb",s->rxChannels.size(),45);
    s->txPorts=ports(cfg,"TxRFPorts","TxRFPort",s->txChannels.size());
    s->rxPorts=ports(cfg,"RxRFPorts","RxRFPort",s->rxChannels.size());
    for(auto& port:s->txPorts)require(port=="A" || port=="B","Invalid TX RF port");
    for(auto& port:s->rxPorts)require(port=="A_BALANCED" || port=="B_BALANCED" || port=="C_BALANCED","Invalid RX RF port");
    s->maxClippedChannels.assign(s->rxChannels.size(),0);s->maxRailChannels.assign(s->rxChannels.size(),0);
    if(mxGetField(cfg,0,"RxClippingMode")){
        auto mode=number(cfg,"RxClippingMode");require(mode==0 || mode==1 || mode==2,"RxClippingMode must be zero, one or two");
        s->sustainedRailClipping=mode!=0;s->observeRailClipping=mode==2;
    }
    if(mxGetField(cfg,0,"RxRailFractionLimit"))s->railFractionLimit=number(cfg,"RxRailFractionLimit");
    if(mxGetField(cfg,0,"RxRailWindowSeconds"))s->railWindowSeconds=number(cfg,"RxRailWindowSeconds");
    if(mxGetField(cfg,0,"RxSevereRailFractionLimit"))s->severeRailFractionLimit=number(cfg,"RxSevereRailFractionLimit");
    if(mxGetField(cfg,0,"RxRailBlocksToStop"))s->railBlocksToStop=countField(cfg,"RxRailBlocksToStop",2,32);
    require(s->railFractionLimit>=0 && s->railFractionLimit<=0.01,"Invalid RX rail fraction limit");
    require(s->railWindowSeconds>=0.05 && s->railWindowSeconds<=2,"Invalid RX rail window seconds");
    require(s->severeRailFractionLimit>s->railFractionLimit && s->severeRailFractionLimit<=0.05,"Invalid severe RX rail fraction limit");
    s->lastClippedChannels.assign(s->rxChannels.size(),0);s->lastRailChannels.assign(s->rxChannels.size(),0);
    s->nearRailWarningBlocks.assign(s->rxChannels.size(),0);s->railWarningBlocks.assign(s->rxChannels.size(),0);
    s->railHotBlocks.assign(s->rxChannels.size(),0);s->maxRailHotBlocks.assign(s->rxChannels.size(),0);
    s->railHotIndices.resize(s->rxChannels.size());
    for(auto& hot:s->railHotIndices)hot.reserve(s->railBlocksToStop);
    s->rxPower.assign(s->rxChannels.size(),0);s->rxPeaks.assign(s->rxChannels.size(),0);
    s->txPower.assign(s->txChannels.size(),0);s->txPeaks.assign(s->txChannels.size(),0);
    s->mockRxGains=expanded(cfg,"MockRxGainLinear",s->rxChannels.size(),1);
    for(auto gain:s->mockRxGains)require(gain>=0 && gain<=64,"Invalid mock RX gain");
    s->txLayout=mockLayout(cfg,"MockTxStrideBytes","MockTxOffsets",s->txChannels.size());
    s->rxLayout=mockLayout(cfg,"MockRxStrideBytes","MockRxOffsets",s->rxChannels.size());
    require(s->blockSamples*(s->rxLayout.stride+s->txLayout.stride)<=67108864,"Scan working buffers exceed 64 MiB");
    require(s->mock || (!mxGetField(cfg,0,"MockTxStrideBytes") && !mxGetField(cfg,0,"MockTxOffsets")
        && !mxGetField(cfg,0,"MockRxStrideBytes") && !mxGetField(cfg,0,"MockRxOffsets")
        && !mxGetField(cfg,0,"MockRxGainLinear")),"Mock controls are not valid for hardware");
    auto direction=textField(cfg,"Direction");
    s->cyclic=period!=nullptr;
    require(!s->lowLatencyMode || !s->cyclic,"LowLatencyMode does not support cyclic TX");
    require(!s->serializedIO || !s->cyclic,"SerializedIO does not support cyclic TX");
    if(mxGetField(cfg,0,"FIRConfig")) {
        s->firEnabled=true;s->firFactor=static_cast<int>(countField(cfg,"FIRFactor",2,4));
        require((s->firFactor==2 || s->firFactor==4) && s->rate*s->firFactor>=2083334
            && s->rate*s->firFactor<=40000000,"Invalid hardware FIR rate/factor");
        require(textField(cfg,"FIRConfig").size()<=8192,"FIR configuration too large");
    }
    if(mxGetField(cfg,0,"RxBlockLimit")) {
        auto limit=number(cfg,"RxBlockLimit");require(limit>=0 && limit<=256 && std::fmod(limit,1)==0,"Invalid RX block limit");s->rxBlockLimit=static_cast<size_t>(limit);
    }
    if(mxGetField(cfg,0,"RxKernelBuffers")) {
        auto buffers=number(cfg,"RxKernelBuffers");require(buffers>=1 && buffers<=64 && std::fmod(buffers,1)==0,"Invalid RX kernel buffers");s->rxKernelBuffers=static_cast<size_t>(buffers);
    }
    if(mxGetField(cfg,0,"TxKernelBuffers"))
        s->txKernelBuffers=countField(cfg,"TxKernelBuffers",1,s->lowLatencyMode?8:4);
    require(!s->lowLatencyMode || (s->txKernelBuffers<=8 && s->rxKernelBuffers==2),
        "LowLatencyMode requires one to eight TX kernel buffers with RX2 kernel buffers");
    s->txEnabled=direction=="both" || direction=="tx";s->rxEnabled=direction=="both" || direction=="rx";
    if(mxGetField(cfg,0,"PrioritizeUSB")){
        const auto enabled=number(cfg,"PrioritizeUSB");
        require(enabled==0 || enabled==1,"PrioritizeUSB must be zero or one");
        s->prioritizeUSB=enabled==1;
        require(!s->prioritizeUSB || (s->lowLatencyMode && s->txKernelBuffers==8 &&
            s->txEnabled && s->rxEnabled && !s->cyclic),"USB priority requires duplex low latency TX8/RX2");
    }
    if(mxGetField(cfg,0,"TXPermitMode")){
        auto permit=number(cfg,"TXPermitMode");require(permit==0 || permit==1,"TXPermitMode must be zero or one");
        s->txPermitMode=permit==1;
    }
    if(mxGetField(cfg,0,"TXPermitMaxBlocks"))s->txPermitMaxBlocks=countField(cfg,"TXPermitMaxBlocks",1,64);
    require(!s->txPermitMode || (s->txEnabled && !s->cyclic),"TX permits require noncyclic TX");
    s->txPrimingRequired=s->lowLatencyMode && !s->mock && s->txEnabled && !s->cyclic;
    require(s->txEnabled || s->rxEnabled,"Invalid direction");
    require(s->blockSamples>=4096 && s->blockSamples<=1048576 && s->blockSamples%2==0,"Invalid block samples");
    require(s->rate>=65105 && s->rate<=61440000 && s->peak>0 && s->peak<=0.8,"Invalid rate or peak");
    s->railWindowBlocks=static_cast<uint64_t>(std::ceil(s->rate*s->railWindowSeconds/s->blockSamples));
    require(!s->sustainedRailClipping || s->railWindowBlocks>=s->railBlocksToStop,"RX rail sample window is too short for the block count");
    require(s->maxSeconds>0 && s->maxSeconds<=3600 && s->rxCapacity>=1 && s->rxCapacity<=64 && s->txCapacity>=1 && s->txCapacity<=16,"Invalid time/queue limits");
    if(mxGetField(cfg,0,"TxGapThresholdSeconds")){
        require(s->txEnabled && !s->cyclic,"TX gap trace requires noncyclic TX");
        s->txTrace.configure(number(cfg,"TxGapThresholdSeconds"),s->maxSeconds);
        s->pushTrace.configure(s->maxSeconds*s->rate/s->blockSamples);
    }
    if(mxGetField(cfg,0,"TxEnqueueTraceCapacity")){
        require(s->txTrace.threshold>0 && !s->txPermitMode,
            "TX enqueue trace requires non-permit TX with push tracing");
        s->enqueueTrace.rows.resize(countField(cfg,"TxEnqueueTraceCapacity",1,16777216/sizeof(TXEnqueueTrace::Row)));
    }
    require((s->rxCapacity*s->rxChannels.size()+s->txCapacity*s->txChannels.size())*s->blockSamples<=16777216,"Queue channel-sample cap exceeded");
    require(s->rxKernelBuffers*s->blockSamples*s->rxChannels.size()<=16777216,"RX kernel channel-sample cap exceeded");
    if(auto diagnostic=mxGetField(cfg,0,"FaultDiagnostics")){
        require(mxIsStruct(diagnostic) && mxGetNumberOfElements(diagnostic)==1,"FaultDiagnostics must be a scalar struct");
        auto enabled=mxGetField(diagnostic,0,"Enabled");
        require(enabled && mxIsLogicalScalar(enabled),"FaultDiagnostics.Enabled must be logical scalar");
        s->diagnosticEnabled=mxIsLogicalScalarTrue(enabled);
        s->diagnosticRequestedRingBlocks=countField(diagnostic,"RXRingBlocks",1,64);
        s->diagnosticMaxIQBytes=countField(diagnostic,"MaxIQBytes",65536,16777216);
        if(s->diagnosticEnabled){
            size_t rxBytes=s->blockSamples*4*s->rxChannels.size(),txBytes=s->blockSamples*4*s->txChannels.size();
            require(s->diagnosticMaxIQBytes>=rxBytes+txBytes,"FaultDiagnostics.MaxIQBytes must fit one RX and one TX raw block");
            s->diagnosticRingBlocks=std::min(s->diagnosticRequestedRingBlocks,(s->diagnosticMaxIQBytes-txBytes)/rxBytes);
        }
    }
    if(auto injected=mxGetField(cfg,0,"MockFault")){
        require(s->mock,"MockFault is forbidden in hardware mode");
        require(mxIsStruct(injected) && mxGetNumberOfElements(injected)==1,"MockFault must be a scalar struct");
        s->mockFaultOperation=textField(injected,"Operation");
        require(s->mockFaultOperation=="rx.refill" || s->mockFaultOperation=="tx.push","Invalid mock fault operation");
        s->mockFaultAfterBlocks=countField(injected,"AfterBlocks",1,1000000);
        auto code=number(injected,"ReturnCode");
        size_t expected=s->blockSamples*(s->mockFaultOperation=="rx.refill"?s->rxLayout.stride:s->txLayout.stride);
        require(std::fmod(code,1)==0 && ((code<0 && code>=-4095) || (code>=0 && code<double(expected))),"MockFault.ReturnCode must be negative errno or a short positive block");
        s->mockFaultReturnCode=static_cast<long long>(code);
    }
    if(s->cyclic) {
        require(s->txEnabled && s->rxEnabled && s->rxBlockLimit>0,"Cyclic capture needs both directions and a finite RX block limit");
        auto samples=mxGetM(period);
        require(samples>=2 && samples%2==0 && samples*s->txChannels.size()<=16777216,"Invalid cyclic period size/type");
        s->cyclicIQ=convertInput(period,samples,s->peaks);
    }
    const double bandwidth=mxGetField(cfg,0,"RFBandwidthHz")?number(cfg,"RFBandwidthHz"):13600000;
    const auto gainSource=mxGetField(cfg,0,"RxGainSource")?textField(cfg,"RxGainSource"):std::string("Manual");
    require(bandwidth>=200000 && bandwidth<=20000000 && std::fmod(bandwidth,1)==0,"Invalid Pluto RF bandwidth (200 kHz to 20 MHz)");
    require(gainSource=="Manual" || gainSource=="AGC Slow Attack" || gainSource=="AGC Fast Attack","Invalid RX gain source");
    const std::string gainMode=gainSource=="Manual"?"manual":(gainSource=="AGC Slow Attack"?"slow_attack":"fast_attack");
    if(!s->mock) {
        const double gain=s->txGains.front(),rxGain=s->rxGains.front();
        // FDD callers set each LO explicitly; legacy sessions retain their common LO.
        const double rxFrequency=mxGetField(cfg,0,"RxFrequencyHz")?number(cfg,"RxFrequencyHz"):number(cfg,"CenterFrequencyHz");
        const double txFrequency=mxGetField(cfg,0,"TxFrequencyHz")?number(cfg,"TxFrequencyHz"):number(cfg,"CenterFrequencyHz");
        const auto connection=textField(cfg,"Connection");
        require(connection=="antennas" || connection=="cable","Explicit RF connection required");
        for(size_t c=0;c<s->txGains.size();++c){auto g=s->txGains[c];
            require(connection!="cable" || (g<=-40 && s->peaks[c]<=0.2),"Direct cable safety limit");
            require(g>=-89.75 && g<=0 && std::fmod(g*4,1)==0,"Invalid TX gain");}
        require(rxFrequency>=325000000 && rxFrequency<=3800000000,"Pluto RX frequency range is 325 MHz to 3.8 GHz");
        require(txFrequency>=325000000 && txFrequency<=3800000000,"Pluto TX frequency range is 325 MHz to 3.8 GHz");
        for(auto g:s->rxGains)require(gainSource!="Manual" || (g>=(rxFrequency<1300000000?-1:-3) && g<=(rxFrequency<1300000000?73:71) && std::fmod(g,1)==0),"Invalid manual RX gain");
        require(s->firEnabled || s->rate>=2083334,"Native FIR bypass requires hardware sample rate >= 2083334 Hz");
        s->serial=textField(cfg,"Serial");s->uri=textField(cfg,"URI");
        require(!s->serial.empty(),"Explicit Pluto serial required");
        if(s->uri.empty()) {
            // Discover afresh unless the caller preflighted both radios before opening either.
            auto scan=iio_create_scan_context("usb",0); require(scan!=nullptr,"USB scan unavailable");
            iio_context_info** list=nullptr; auto count=iio_scan_context_get_info_list(scan,&list);std::string discovered;
            if(count>0) for(ptrdiff_t k=0;k<count;++k){
                const char* desc=iio_context_info_get_description(list[k]);
                if(desc && std::string(desc).find(s->serial)!=std::string::npos){require(discovered.empty(),"Ambiguous Pluto serial");discovered=iio_context_info_get_uri(list[k]);}
            }
            if(list)iio_context_info_list_free(list);iio_scan_context_destroy(scan);
            require(!discovered.empty(),"Requested Pluto serial not found in USB scan");
            s->uri=discovered;
        }
        require(s->uri.rfind("usb:",0)==0 && s->uri.size()>4,"Explicit native URI must select a USB device");
#ifdef _WIN32
        const bool boostUSB=s->lowLatencyMode && s->txEnabled && s->txKernelBuffers==8;
        auto before=boostUSB?USBWorker::threads():std::vector<DWORD>{};
#endif
        s->ctx=iio_create_context_from_uri(s->uri.c_str());require(s->ctx!=nullptr,"Cannot open USB context");
#ifdef _WIN32
        if(boostUSB)s->usbWorker.boost(before,s->prioritizeUSB?THREAD_PRIORITY_HIGHEST:THREAD_PRIORITY_ABOVE_NORMAL);
        require(s->placement.bind(s->usbWorker.handle),"Cannot bind a unique USB helper");
#endif
        require(iio_context_set_timeout(s->ctx,2000)==0,"Cannot set I/O timeout");
        const char* serial=iio_context_get_attr_value(s->ctx,"hw_serial");
        require(serial && s->serial==serial,"Pluto context serial mismatch");
        const char* fw=iio_context_get_attr_value(s->ctx,"fw_version");if(fw)s->firmware=fw;
        const char* model=iio_context_get_attr_value(s->ctx,"hw_model");if(model)s->model=model;
        auto phy=iio_context_find_device(s->ctx,"ad9361-phy");require(phy!=nullptr,"AD9361 PHY not found");
        // Resolve every requested PHY and scan element before any profile write.
        for(auto id:s->rxChannels)s->rxPhy.push_back(channel(phy,("voltage"+std::to_string(id-1)).c_str(),false));
        for(auto id:s->txChannels)s->txPhy.push_back(channel(phy,("voltage"+std::to_string(id-1)).c_str(),true));
        auto preflight=[&](bool rx){
            if(!(rx?s->rxEnabled:s->txEnabled))return;
            auto d=iio_context_find_device(s->ctx,rx?"cf-ad9361-lpc":"cf-ad9361-dds-core-lpc");require(d,"Requested stream device missing");
            auto& selected=rx?s->rxScan:s->txScan;auto& ids=rx?s->rxChannels:s->txChannels;
            if(rx)s->rxDevice=d;else s->txDevice=d;
            for(auto id:ids)for(int q=0;q<2;++q){auto c=channel(d,("voltage"+std::to_string(2*(id-1)+q)).c_str(),!rx);validateScanFormat(c,rx);selected.push_back(c);}
        };
        preflight(true);preflight(false);
        auto r=s->rxPhy.front(),t=s->txPhy.front();
        // Move to a valid staging rate before disabling the old FIR.
        // No IQ buffers exist yet; this is an explicit configured session.
        if(s->firEnabled) {
            writeInteger(r,"sampling_frequency",3000000);writeInteger(t,"sampling_frequency",3000000);
            auto enable=channel(phy,"out",false);
            writeInteger(enable,"voltage_filter_fir_en",0);
            const auto config=textField(cfg,"FIRConfig");
            require(iio_device_attr_write_raw(phy,"filter_fir_config",config.data(),config.size())==static_cast<ptrdiff_t>(config.size()),"Cannot load hardware FIR");
            writeInteger(enable,"voltage_filter_fir_en",1);
            char value[256]={0};int rn=0,rd=0,tn=0,td=0;
            require(iio_device_attr_read(phy,"filter_fir_config",value,sizeof(value)-1)>=0
                && std::sscanf(value,"FIR Rx: %d,%d Tx: %d,%d",&rn,&rd,&tn,&td)==4
                && rn==128 && tn==128 && rd==s->firFactor && td==s->firFactor,"FIR profile readback mismatch");
            s->firReadback=value;
        } else {
            long long enabled=0;
            auto enable=channel(phy,"out",false);
            require(iio_channel_attr_read_longlong(enable,"voltage_filter_fir_en",&enabled)>=0,"Cannot query combined FIR state");
            if(enabled) {
                writeInteger(r,"sampling_frequency",3000000);writeInteger(t,"sampling_frequency",3000000);
                writeInteger(enable,"voltage_filter_fir_en",0);
            }
            verifyInteger(r,"filter_fir_en",0,0);verifyInteger(t,"filter_fir_en",0,0);
        }
        writeInteger(r,"sampling_frequency",static_cast<long long>(s->rate));
        writeInteger(t,"sampling_frequency",static_cast<long long>(s->rate));
        writeInteger(r,"rf_bandwidth",static_cast<long long>(bandwidth));writeInteger(t,"rf_bandwidth",static_cast<long long>(bandwidth));
        s->rxBandwidth=verifyInteger(r,"rf_bandwidth",bandwidth,0);s->txBandwidth=verifyInteger(t,"rf_bandwidth",bandwidth,0);
        auto rlo=channel(phy,"altvoltage0",true),tlo=channel(phy,"altvoltage1",true);
        writeInteger(rlo,"frequency",static_cast<long long>(rxFrequency));writeInteger(tlo,"frequency",static_cast<long long>(txFrequency));
        s->rxGainSource=gainSource;
        for(size_t c=0;c<s->rxPhy.size();++c){auto phyChannel=s->rxPhy[c];
            require(iio_channel_attr_write(phyChannel,"gain_control_mode",gainMode.c_str())>=0,"Cannot set RX gain mode");
            verifyText(phyChannel,"gain_control_mode",gainMode);
            if(gainSource=="Manual")writeDouble(phyChannel,"hardwaregain",s->rxGains[c]);
            s->rxGains[c]=gainSource=="Manual"?verifyDouble(phyChannel,"hardwaregain",s->rxGains[c]):readDouble(phyChannel,"hardwaregain");
            if(!s->rxPorts.empty()){
                if(readText(phyChannel,"rf_port_select")!=s->rxPorts[c])
                    require(iio_channel_attr_write(phyChannel,"rf_port_select",s->rxPorts[c].c_str())>=0,"Cannot set RX RF port");
                verifyText(phyChannel,"rf_port_select",s->rxPorts[c]);
            }
        }
        for(size_t c=0;c<s->txPhy.size();++c){auto phyChannel=s->txPhy[c];
            writeDouble(phyChannel,"hardwaregain",s->txGains[c]);s->txGains[c]=verifyDouble(phyChannel,"hardwaregain",s->txGains[c]);
            if(!s->txPorts.empty()){
                if(readText(phyChannel,"rf_port_select")!=s->txPorts[c])
                    require(iio_channel_attr_write(phyChannel,"rf_port_select",s->txPorts[c].c_str())>=0,"Cannot set TX RF port");
                verifyText(phyChannel,"rf_port_select",s->txPorts[c]);
            }
        }
        if(s->rxPorts.empty())for(auto c:s->rxPhy)s->rxPorts.push_back(readText(c,"rf_port_select"));
        if(s->txPorts.empty())for(auto c:s->txPhy)s->txPorts.push_back(readText(c,"rf_port_select"));
        s->rxRate=verifyInteger(r,"sampling_frequency",s->rate);s->txRate=verifyInteger(t,"sampling_frequency",s->rate);
        s->rxFrequency=verifyInteger(rlo,"frequency",rxFrequency,5);s->txFrequency=verifyInteger(tlo,"frequency",txFrequency,5);
        s->rxGain=s->rxGains.front();s->txGain=s->txGains.front();
        verifyInteger(r,"filter_fir_en",s->firEnabled?1:0,0);verifyInteger(t,"filter_fir_en",s->firEnabled?1:0,0);
        s->profileConfigured=true;
        // Upload the cyclic TX period before starting the RX DMA window.
        auto createTx=[&](){
            auto d=s->txDevice;
            require(iio_device_set_kernel_buffers_count(d,static_cast<unsigned int>(s->txKernelBuffers))==0,"Cannot set bounded TX kernel buffers");
            for(size_t k=0;k<iio_device_get_channels_count(d);++k){auto c=iio_device_get_channel(d,static_cast<unsigned int>(k));if(iio_channel_is_scan_element(c))iio_channel_disable(c);}
            for(auto c:s->txScan)iio_channel_enable(c);
            size_t samples=s->cyclic?s->cyclicIQ.size()/(2*s->txChannels.size()):s->blockSamples;
            s->txBuffer=iio_device_create_buffer(d,samples,s->cyclic);require(s->txBuffer!=nullptr,"Cannot create TX buffer");
            s->txLayout=bufferLayout(s->txBuffer,s->txScan);
            require(iio_device_get_sample_size(d)==static_cast<ptrdiff_t>(s->txLayout.stride),"TX sample size and stride disagree");
            if(s->cyclic){
                scatter(static_cast<char*>(iio_buffer_start(s->txBuffer)),samples,s->cyclicIQ,s->txLayout);s->started=Clock::now();auto timer=Clock::now();
                require(iio_buffer_push(s->txBuffer)==static_cast<ptrdiff_t>(samples*s->txLayout.stride),"Cyclic TX initial push failed");
                s->txIOSeconds=seconds(timer);s->pushes=s->queued=s->completed=1;
                s->measureTx(s->cyclicIQ,samples);
            }
        };
        if(s->cyclic && s->txEnabled)createTx();
        if(s->rxEnabled){
            auto d=s->rxDevice;
            require(iio_device_set_kernel_buffers_count(d,static_cast<unsigned int>(s->rxKernelBuffers))==0,"Cannot set bounded RX kernel buffers");
            for(size_t k=0;k<iio_device_get_channels_count(d);++k){auto c=iio_device_get_channel(d,static_cast<unsigned int>(k));if(iio_channel_is_scan_element(c))iio_channel_disable(c);}
            for(auto c:s->rxScan)iio_channel_enable(c);
            s->rxBuffer=iio_device_create_buffer(d,s->blockSamples,false);require(s->rxBuffer!=nullptr,"Cannot create RX buffer");
            s->rxLayout=bufferLayout(s->rxBuffer,s->rxScan);
            require(iio_device_get_sample_size(d)==static_cast<ptrdiff_t>(s->rxLayout.stride),"RX sample size and stride disagree");
        }
        if(!s->cyclic && s->txEnabled)createTx();
    }
    if(!s->mock){bool ignored=false;
        if(s->rxEnabled){s->rxFlags=s->flags(s->rxDevice,4,true,ignored);s->initialRxOverflow=ignored;}
        if(s->txEnabled){s->txFlags=s->flags(s->txDevice,1,true,ignored);s->initialTxUnderflow=ignored;}
    }
    if(s->diagnosticEnabled)s->runtime=runtimeIdentity(s->ctx);
    if(!s->cyclic || s->mock)s->started=Clock::now();
    if(s->cyclic && s->mock)s->pushes=s->queued=s->completed=1;
    session=std::move(s);mexLock();
    if(session->rxEnabled && !session->mock)session->rxThread=std::thread([]{session->rxLoop();});
    if((session->txEnabled && !session->cyclic) || session->mock)session->txThread=std::thread([]{session->txLoop();});
    if(session->txPrimingRequired){
        auto primeClock=Clock::now();
        while(!session->txPrimed.load(std::memory_order_acquire) && !session->stopping
                && seconds(primeClock)<2 && seconds(session->started)<session->maxSeconds)
            std::this_thread::sleep_for(std::chrono::milliseconds(1));
        if(!session->txPrimed.load() && !session->stopping)
            session->fail("TX startup priming did not complete within its bounded deadline","tx.prime");
    }
    if(!session->mock && !session->cyclic && !session->stopping)
        session->monitorThread=std::thread([]{session->monitorLoop();});
}
static void put(mxArray* s,const char* key,double value){mxSetField(s,0,key,mxCreateDoubleScalar(value));}
template<class T> static void putVector(mxArray* s,const char* key,const std::vector<T>& values) {
    if(mxGetFieldNumber(s,key)<0)mxAddField(s,key);auto a=mxCreateDoubleMatrix(1,values.size(),mxREAL);
    auto p=mxGetPr(a);for(size_t k=0;k<values.size();++k)p[k]=static_cast<double>(values[k]);mxSetField(s,0,key,a);
}
static void putPorts(mxArray* s,const char* key,const std::vector<std::string>& values) {
    if(mxGetFieldNumber(s,key)<0)mxAddField(s,key);auto a=mxCreateCellMatrix(1,values.size());
    for(size_t k=0;k<values.size();++k)mxSetCell(a,k,mxCreateString(values[k].c_str()));mxSetField(s,0,key,a);
}
static mxArray* rawIQ(const std::vector<int16_t>& data,size_t channels) {
    size_t words=2*channels,n=data.size()/words;
    auto out=mxCreateNumericMatrix(n,words,mxINT16_CLASS,mxREAL);auto dst=static_cast<int16_t*>(mxGetData(out));
    for(size_t k=0;k<n;++k)for(size_t c=0;c<words;++c)dst[k+c*n]=data[k*words+c];
    return out;
}
static mxArray* faultDiagnostics() {
    auto& s=*session;std::lock_guard<std::mutex> g(s.mutex);
    require(s.stopping && !s.txThread.joinable() && !s.rxThread.joinable() && !s.monitorThread.joinable(),
        "Fault IQ is available only after quiesce");
    const char* fields[]={"SchemaVersion","Enabled","Event","Runtime","RXBlocks","FailedTXRawIQ", "RetainedIQBytes","MaxIQBytes","RequestedRXRingBlocks","EffectiveRXRingBlocks", "RXChannels","TXChannels","RXStrideBytes","TXStrideBytes","RXScanOffsetsBytes","TXScanOffsetsBytes","IQFormat","HardwareUsed","Serial","URI","SampleRateHz"};
    auto out=mxCreateStructMatrix(1,1,sizeof(fields)/sizeof(fields[0]),fields);
    put(out,"SchemaVersion",1);mxSetField(out,0,"Enabled",mxCreateLogicalScalar(s.diagnosticEnabled));
    put(out,"MaxIQBytes",double(s.diagnosticMaxIQBytes));put(out,"RequestedRXRingBlocks",double(s.diagnosticRequestedRingBlocks));
    put(out,"EffectiveRXRingBlocks",double(s.diagnosticRingBlocks));put(out,"RXStrideBytes",double(s.rxLayout.stride));put(out,"TXStrideBytes",double(s.txLayout.stride));
    putVector(out,"RXChannels",s.rxChannels);putVector(out,"TXChannels",s.txChannels);
    putVector(out,"RXScanOffsetsBytes",s.rxLayout.offsets);putVector(out,"TXScanOffsetsBytes",s.txLayout.offsets);
    mxSetField(out,0,"IQFormat",mxCreateString("int16 samples-by-component [I1 Q1 I2 Q2]; RX signed12 codes /2048, TX signed16 codes /32767; scan padding removed"));
    put(out,"HardwareUsed",!s.mock);put(out,"SampleRateHz",s.rate);
    mxSetField(out,0,"Serial",mxCreateString(s.serial.c_str()));mxSetField(out,0,"URI",mxCreateString(s.uri.c_str()));
    const char* ef[]={"HasFault","Operation","Message","ReturnCode","ErrorText","ActualBytes","ExpectedBytes", "ElapsedSeconds","CallSeconds","StoppingBeforeCall","RXBlockIndex","TXSubmission","TXIdle", "RXQueueDepth","TXQueueDepth","NearRailCounts","RailCounts","BlockRMS","BlockPeak"};
    auto event=mxCreateStructMatrix(1,1,sizeof(ef)/sizeof(ef[0]),ef);auto& f=s.fault;
    mxSetField(event,0,"HasFault",mxCreateLogicalScalar(f.valid));
    mxSetField(event,0,"Operation",mxCreateString(f.operation.c_str()));mxSetField(event,0,"Message",mxCreateString(f.message.c_str()));
    put(event,"ReturnCode",double(f.returnCode));put(event,"ActualBytes",double(f.actualBytes));put(event,"ExpectedBytes",double(f.expectedBytes));
    char errorText[256]={0};if(f.returnCode<0)iio_strerror(static_cast<int>(-f.returnCode),errorText,sizeof(errorText));
    mxSetField(event,0,"ErrorText",mxCreateString(errorText));put(event,"ElapsedSeconds",f.elapsedSeconds);put(event,"CallSeconds",f.callSeconds);
    mxSetField(event,0,"StoppingBeforeCall",mxCreateLogicalScalar(f.stopBeforeCall));
    mxSetField(event,0,"TXIdle",mxCreateLogicalScalar(f.txIdle));put(event,"RXBlockIndex",double(f.rxBlockIndex));put(event,"TXSubmission",double(f.txSubmission));
    put(event,"RXQueueDepth",double(f.rxQueueDepth));put(event,"TXQueueDepth",double(f.txQueueDepth));
    putVector(event,"NearRailCounts",f.nearRailCounts);putVector(event,"RailCounts",f.railCounts);putVector(event,"BlockRMS",f.blockRMS);putVector(event,"BlockPeak",f.blockPeak);
    mxSetField(out,0,"Event",event);
    const char* rf[]={"LibIIOVersion","LibIIOPath","LibUSBVersion","LibUSBPath","ContextVersion","PathsAreLoadedModules"};
    auto runtime=mxCreateStructMatrix(1,1,sizeof(rf)/sizeof(rf[0]),rf);
    mxSetField(runtime,0,"LibIIOVersion",mxCreateString(s.runtime.libraryVersion.c_str()));mxSetField(runtime,0,"LibIIOPath",mxCreateString(s.runtime.libraryPath.c_str()));
    mxSetField(runtime,0,"LibUSBVersion",mxCreateString(s.runtime.usbVersion.c_str()));mxSetField(runtime,0,"LibUSBPath",mxCreateString(s.runtime.usbLibraryPath.c_str()));
    mxSetField(runtime,0,"ContextVersion",mxCreateString(s.runtime.contextVersion.c_str()));
    mxSetField(runtime,0,"PathsAreLoadedModules",mxCreateLogicalScalar(true));mxSetField(out,0,"Runtime",runtime);
    const char* bf[]={"RawIQ","Index","ElapsedSeconds","ReadSeconds"};
    size_t count=f.valid?s.diagnosticRX.size():0,bytes=0;
    auto blocks=mxCreateStructMatrix(1,count,sizeof(bf)/sizeof(bf[0]),bf);
    for(size_t k=0;k<count;++k){auto& b=s.diagnosticRX[k];
        mxSetField(blocks,k,"RawIQ",rawIQ(b.iq,s.rxChannels.size()));bytes+=b.iq.size()*sizeof(int16_t);
        mxSetField(blocks,k,"Index",mxCreateDoubleScalar(double(b.index)));mxSetField(blocks,k,"ElapsedSeconds",mxCreateDoubleScalar(b.elapsed));
        mxSetField(blocks,k,"ReadSeconds",mxCreateDoubleScalar(b.readSeconds));
    }
    mxSetField(out,0,"RXBlocks",blocks);mxSetField(out,0,"FailedTXRawIQ",rawIQ(s.failedTXRawIQ,s.txChannels.size()));
    bytes+=s.failedTXRawIQ.size()*sizeof(int16_t);put(out,"RetainedIQBytes",double(bytes));
    return out;
}
static uint64_t permitGeneration(const mxArray* value,bool allowZero=false) {
    require(value && mxIsDouble(value) && !mxIsComplex(value) && !mxIsSparse(value)
        && mxGetNumberOfElements(value)==1,"Permit generation must be a scalar double integer");
    const double generation=mxGetScalar(value);
    require(std::isfinite(generation) && generation>=(allowZero?0:1)
        && generation<=9007199254740991.0 && std::floor(generation)==generation,"Invalid permit generation");
    return static_cast<uint64_t>(generation);
}
static mxArray* txFence(uint64_t generation) {
    auto& s=*session;
    uint64_t actual,target,completed,zeros,required;bool match,closed,drained,running;
    {
        std::lock_guard<std::mutex> lock(s.mutex);
        require(s.txPermitMode,"TX permit mode is disabled");
        actual=s.txPermitGeneration;target=s.txPermitTarget;completed=s.completed;
        zeros=s.txPermitZeroPushes;required=s.txKernelBuffers+2;
        match=generation==actual;closed=!s.txPermitOpen;
        running=!s.stopping && s.error.empty() && seconds(s.started)<s.maxSeconds;
        drained=match && s.txPermitDrainedLocked();
    }
    const char* fields[]={"Generation","Match","Closed","Drained","Target","Completed",
        "ZeroPushesRequired","ZeroPushesCompleted","Running","RFQualified"};
    auto out=mxCreateStructMatrix(1,1,10,fields);
    put(out,"Generation",double(actual));put(out,"Match",match);put(out,"Closed",closed);
    put(out,"Drained",drained);put(out,"Target",double(target));put(out,"Completed",double(completed));
    put(out,"ZeroPushesRequired",double(required));put(out,"ZeroPushesCompleted",double(zeros));
    put(out,"Running",running);put(out,"RFQualified",false);return out;
}
template<class Trace>
static mxArray* txTraceTable(const Trace& trace,const TXGapTrace& clock,size_t first=0,bool worker=true) {
    const char* names[]={"ThreadID","FrequencyHz","Dropped","Columns","Rows"};
    auto out=mxCreateStructMatrix(1,1,worker?5:4,worker?names:names+1);
    if(worker)put(out,"ThreadID",clock.threadID);
    put(out,"FrequencyHz",clock.frequencyHz);put(out,"Dropped",double(trace.dropped));
    constexpr size_t width=std::tuple_size<typename Trace::Row>::value;
    auto labels=mxCreateCellMatrix(1,width);
    auto values=mxCreateDoubleMatrix(trace.count,width,mxREAL);
    double* data=mxGetPr(values);
    for(size_t col=0;col<width;++col){
        mxSetCell(labels,col,mxCreateString(Trace::columns[col]));
        for(size_t row=0;row<trace.count;++row)
            data[col*trace.count+row]=trace.rows[(first+row)%trace.rows.size()][col];
    }
    mxSetField(out,0,"Columns",labels);mxSetField(out,0,"Rows",values);
    return out;
}
static mxArray* stats() {
    auto& s=*session;
    // A MEX entry owns the Session lifetime. Profile/layout fields are immutable
    // while I/O runs; stop/readback runs on this same MEX thread before stats().
    // Copy worker-owned state, then release the I/O mutex before MATLAB allocates.
    struct Snapshot {
        Session::TXTiming timing;
        uint64_t reads,pushes,dropped,rejected,idle,queued,completed,txLevelSamples;
        uint64_t flagPolls,rxOverflowIntervals,txUnderflowIntervals,txPrimedBlocks;
        size_t rxQueueDepth,txQueueDepth,maxRxDepth,maxTxDepth;
        double rxIOSeconds,txIOSeconds,maxClipped,maxRail,txPrimingSeconds,elapsedSeconds;
        bool rxFlags,txFlags,firstRxOverflow,firstTxUnderflow,stopping,txPrimed;
        bool txPrimingUnderflow,txPrimingFlagAvailable;
        std::vector<double> maxClippedChannels,maxRailChannels,rxPower,rxPeaks,txPower,txPeaks;
        std::vector<double> lastClippedChannels,lastRailChannels;
        std::vector<uint64_t> nearRailWarningBlocks,railWarningBlocks,railHotBlocks,maxRailHotBlocks;
        std::string error;
    } snapshot;
    // Channel counts do not change during a session; preallocate outside mutex.
    snapshot.maxClippedChannels.reserve(s.rxChannels.size());snapshot.maxRailChannels.reserve(s.rxChannels.size());
    snapshot.rxPower.reserve(s.rxChannels.size());snapshot.rxPeaks.reserve(s.rxChannels.size());
    snapshot.txPower.reserve(s.txChannels.size());snapshot.txPeaks.reserve(s.txChannels.size());
    snapshot.lastClippedChannels.reserve(s.rxChannels.size());snapshot.lastRailChannels.reserve(s.rxChannels.size());
    snapshot.nearRailWarningBlocks.reserve(s.rxChannels.size());snapshot.railWarningBlocks.reserve(s.rxChannels.size());
    snapshot.railHotBlocks.reserve(s.rxChannels.size());snapshot.maxRailHotBlocks.reserve(s.rxChannels.size());
    {
        std::lock_guard<std::mutex> g(s.mutex);
        snapshot.reads=s.reads.load();snapshot.pushes=s.pushes;snapshot.dropped=s.dropped;
        snapshot.rejected=s.rejected;snapshot.idle=s.idle;snapshot.queued=s.queued;snapshot.completed=s.completed;
        snapshot.timing=s.timing;snapshot.txLevelSamples=s.txLevelSamples;snapshot.rxQueueDepth=s.rxQueue.size();snapshot.txQueueDepth=s.txQueue.size();
        snapshot.maxRxDepth=s.maxRxDepth;snapshot.maxTxDepth=s.maxTxDepth;
        snapshot.rxIOSeconds=s.rxIOSeconds;snapshot.txIOSeconds=s.txIOSeconds;
        snapshot.maxClipped=s.maxClipped;snapshot.maxRail=s.maxRail;
        snapshot.maxClippedChannels=s.maxClippedChannels;snapshot.maxRailChannels=s.maxRailChannels;
        snapshot.lastClippedChannels=s.lastClippedChannels;snapshot.lastRailChannels=s.lastRailChannels;
        snapshot.nearRailWarningBlocks=s.nearRailWarningBlocks;snapshot.railWarningBlocks=s.railWarningBlocks;
        snapshot.railHotBlocks=s.railHotBlocks;snapshot.maxRailHotBlocks=s.maxRailHotBlocks;
        snapshot.rxPower=s.rxPower;snapshot.rxPeaks=s.rxPeaks;snapshot.txPower=s.txPower;snapshot.txPeaks=s.txPeaks;
        snapshot.rxFlags=s.rxFlags;snapshot.txFlags=s.txFlags;snapshot.flagPolls=s.flagPolls;
        snapshot.rxOverflowIntervals=s.rxOverflowIntervals;snapshot.txUnderflowIntervals=s.txUnderflowIntervals;
        snapshot.firstRxOverflow=s.firstRxOverflow;snapshot.firstTxUnderflow=s.firstTxUnderflow;
        snapshot.txPrimed=s.txPrimed.load();snapshot.txPrimedBlocks=s.txPrimedBlocks;
        snapshot.txPrimingSeconds=s.txPrimingSeconds;snapshot.txPrimingUnderflow=s.txPrimingUnderflow;
        snapshot.txPrimingFlagAvailable=s.txPrimingFlagAvailable;
        snapshot.stopping=s.stopping.load();snapshot.elapsedSeconds=seconds(s.started);snapshot.error=s.error;
    }
    auto gate=s.ioGate.snapshot();
    const char* names[]={"ReadBlocks","PushedBlocks","RxDroppedBlocks","TxRejectedBlocks","IdleBlocks","EnqueuedBlocks","CompletedDataBlocks","RxQueueDepth","TxQueueDepth","MaxRxQueueDepth","MaxTxQueueDepth","RxIOSeconds","TxIOSeconds","MaxClippedFraction","MaxRailFraction","ElapsedSeconds","Running","HardwareOverflowAvailable","HardwareUnderflowAvailable","Error","URI","Serial","Firmware","StatusPolls","RxOverflowIntervals","TxUnderflowIntervals","FirstIntervalRxOverflow","FirstIntervalTxUnderflow","InitialRxOverflow","InitialTxUnderflow","AppliedRxSampleRateHz","AppliedTxSampleRateHz","AppliedRxFrequencyHz","AppliedTxFrequencyHz","AppliedRxGainDb","AppliedTxGainDb","AppliedRxBandwidthHz","AppliedTxBandwidthHz","Model","AppliedRxGainSource"};
    auto o=mxCreateStructMatrix(1,1,sizeof(names)/sizeof(names[0]),names);
    const char* extra[]={"TxCyclic","CyclicPeriodSamples","RxBlockLimit","RxKernelBuffers","TxKernelBuffers","LowLatencyMode","FinalProfileVerified","FinalRxOverflow","FinalTxUnderflow","FinalRxFlagAvailable","FinalTxFlagAvailable","AppliedRxFIREnabled","AppliedTxFIREnabled","FIRFactor","FIRReadback", "ChannelSchemaVersion","TxChannelCount","RxChannelCount","TxStrideBytes","RxStrideBytes","QueueCapacityBytes","RxQueueCapacitySeconds","TxQueueCapacitySeconds","BlockSamplesPerChannel","HardwareUsed","RxBufferBytes","TxBufferBytes","TxLevelSamplesPerChannel"};
    for(auto name:extra)mxAddField(o,name);
#ifdef _WIN32
    if(s.placement.usb){
        mxAddField(o,"USBMask");put(o,"USBMask",double(s.placement.usb));
        mxAddField(o,"PHYMask");put(o,"PHYMask",double(s.placement.phy));
        mxAddField(o,"PHYThreadID");put(o,"PHYThreadID",s.placement.phyTid);
        mxAddField(o,"TXThreadID");put(o,"TXThreadID",s.placement.txTid.load());
        mxAddField(o,"RXThreadID");put(o,"RXThreadID",s.placement.rxTid.load());
        mxAddField(o,"MonitorThreadID");put(o,"MonitorThreadID",s.placement.monitorTid.load());
    }
    mxAddField(o,"USBWorkerPriority");put(o,"USBWorkerPriority",s.usbWorker.applied);
    mxAddField(o,"RXStreamPriority");put(o,"RXStreamPriority",s.rxPriority.load());
    mxAddField(o,"TXStreamPriority");put(o,"TXStreamPriority",s.txPriority.load());
    mxAddField(o,"USBWorkerThreadID");put(o,"USBWorkerThreadID",s.usbWorker.id);
    mxAddField(o,"USBWorkerPriorityBoosted");put(o,"USBWorkerPriorityBoosted",s.usbWorker.boosted);
#endif
    const char* timeFields[]={"TxMaxHostSeconds","TxMaxCallSeconds","TxMaxGapSeconds","TxMaxGapAtSeconds","TxLastUnderflowPollSeconds","TxPriorityBoosted"};
    for(auto name:timeFields)mxAddField(o,name);
    put(o,"TxMaxHostSeconds",snapshot.timing.maxHost);put(o,"TxMaxCallSeconds",snapshot.timing.maxCall);
    put(o,"TxMaxGapSeconds",snapshot.timing.maxGap);put(o,"TxMaxGapAtSeconds",snapshot.timing.gapAt);
    put(o,"TxLastUnderflowPollSeconds",snapshot.timing.lastUnderflowPoll);put(o,"TxPriorityBoosted",snapshot.timing.boosted);
    if(s.txTrace.threshold>0 && !s.txThread.joinable()){
        auto gaps=txTraceTable(s.txTrace,s.txTrace);
        mxAddField(gaps,"ThresholdSeconds");put(gaps,"ThresholdSeconds",s.txTrace.threshold);
        mxAddField(o,"TxGapTrace");mxSetField(o,0,"TxGapTrace",gaps);
        auto calls=txTraceTable(s.pushTrace,s.txTrace,s.pushTrace.first);
        mxAddField(calls,"ExpectedBytes");put(calls,"ExpectedBytes",double(s.blockSamples*s.txLayout.stride));
        mxAddField(o,"TxPushTrace");mxSetField(o,0,"TxPushTrace",calls);
        if(!s.enqueueTrace.rows.empty()){
            const auto& trace=s.enqueueTrace;
            auto attempts=txTraceTable(trace,s.txTrace,trace.first,false);
            mxAddField(attempts,"Capacity");put(attempts,"Capacity",double(trace.rows.size()));
            mxAddField(o,"TxEnqueueTrace");mxSetField(o,0,"TxEnqueueTrace",attempts);
        }
    }
    const char* primeFields[]={"TXPrimed","TXPrimedBlocks","TXPrimingSeconds","TXPrimingUnderflow","TXPrimingFlagAvailable"};
    for(auto name:primeFields)mxAddField(o,name);
    put(o,"TXPrimed",snapshot.txPrimed);put(o,"TXPrimedBlocks",double(snapshot.txPrimedBlocks));
    put(o,"TXPrimingSeconds",snapshot.txPrimingSeconds);put(o,"TXPrimingUnderflow",snapshot.txPrimingUnderflow);
    put(o,"TXPrimingFlagAvailable",snapshot.txPrimingFlagAvailable);
    const char* gateFields[]={"SerializedIO","IOGateCalls","IOGateWaitSeconds","IOGateCallSeconds",
        "IOGateMaxWaitSeconds","IOGateWaiting","IOGateCancelledWaiters","IOGateMaxActive"};
    for(auto name:gateFields)mxAddField(o,name);
    put(o,"SerializedIO",gate.enabled);
    putVector(o,"IOGateCalls",std::vector<uint64_t>(gate.calls.begin(),gate.calls.end()));
    putVector(o,"IOGateWaitSeconds",std::vector<double>(gate.waitSeconds.begin(),gate.waitSeconds.end()));
    putVector(o,"IOGateCallSeconds",std::vector<double>(gate.callSeconds.begin(),gate.callSeconds.end()));
    put(o,"IOGateMaxWaitSeconds",gate.maxWaitSeconds);put(o,"IOGateWaiting",double(gate.waiting));
    put(o,"IOGateCancelledWaiters",double(gate.cancelledWaiters));put(o,"IOGateMaxActive",double(gate.maxActive));
    put(o,"TxCyclic",s.cyclic);put(o,"CyclicPeriodSamples",double(s.cyclicIQ.size()/(2*s.txChannels.size())));put(o,"RxBlockLimit",double(s.rxBlockLimit));put(o,"RxKernelBuffers",double(s.rxKernelBuffers));put(o,"TxKernelBuffers",double(s.txKernelBuffers));put(o,"LowLatencyMode",s.lowLatencyMode);
    put(o,"ChannelSchemaVersion",2);put(o,"TxChannelCount",double(s.txChannels.size()));put(o,"RxChannelCount",double(s.rxChannels.size()));
    put(o,"TxStrideBytes",double(s.txLayout.stride));put(o,"RxStrideBytes",double(s.rxLayout.stride));put(o,"BlockSamplesPerChannel",double(s.blockSamples));
    put(o,"QueueCapacityBytes",double(s.blockSamples*4*(s.txCapacity*s.txChannels.size()+s.rxCapacity*s.rxChannels.size())));
    put(o,"RxQueueCapacitySeconds",s.rxCapacity*s.blockSamples/s.rate);put(o,"TxQueueCapacitySeconds",s.txCapacity*s.blockSamples/s.rate);
    put(o,"RxBufferBytes",double(s.blockSamples*s.rxLayout.stride));
    put(o,"TxBufferBytes",double((s.cyclic?s.cyclicIQ.size()/(2*s.txChannels.size()):s.blockSamples)*s.txLayout.stride));
    put(o,"HardwareUsed",!s.mock);
    putVector(o,"TxChannels",s.txChannels);putVector(o,"RxChannels",s.rxChannels);
    putVector(o,"TxScanOffsetsBytes",s.txLayout.offsets);putVector(o,"RxScanOffsetsBytes",s.rxLayout.offsets);putVector(o,"PeakAmplitudePerChannel",s.peaks);
    putVector(o,"MaxClippedFractionPerChannel",snapshot.maxClippedChannels);putVector(o,"MaxRailFractionPerChannel",snapshot.maxRailChannels);
    auto rms=snapshot.rxPower;for(auto& v:rms)v=std::sqrt(v/std::max(1.0,double(snapshot.reads)*s.blockSamples));
    putVector(o,"RxRMSPerChannel",rms);putVector(o,"RxPeakPerChannel",snapshot.rxPeaks);
    auto txRms=snapshot.txPower;for(auto& v:txRms)v=std::sqrt(v/std::max(1.0,double(snapshot.txLevelSamples)));
    putVector(o,"TxRMSPerChannel",txRms);putVector(o,"TxPeakPerChannel",snapshot.txPeaks);put(o,"TxLevelSamplesPerChannel",double(snapshot.txLevelSamples));
    auto rg=s.rxGains,tg=s.txGains;if(s.mock){for(auto& v:rg)v=std::numeric_limits<double>::quiet_NaN();for(auto& v:tg)v=std::numeric_limits<double>::quiet_NaN();}
    putVector(o,"AppliedRxGainsDb",rg);putVector(o,"AppliedTxGainsDb",tg);
    putPorts(o,"AppliedRxRFPorts",s.mock?std::vector<std::string>{}:s.rxPorts);putPorts(o,"AppliedTxRFPorts",s.mock?std::vector<std::string>{}:s.txPorts);
    put(o,"FinalProfileVerified",s.finalProfileVerified);put(o,"FinalRxOverflow",s.finalRxOverflow);put(o,"FinalTxUnderflow",s.finalTxUnderflow);put(o,"FinalRxFlagAvailable",s.finalRxFlagAvailable);put(o,"FinalTxFlagAvailable",s.finalTxFlagAvailable);
    put(o,"AppliedRxFIREnabled",s.profileConfigured?s.firEnabled:std::numeric_limits<double>::quiet_NaN());put(o,"AppliedTxFIREnabled",s.profileConfigured?s.firEnabled:std::numeric_limits<double>::quiet_NaN());
    put(o,"FIRFactor",s.firFactor);mxSetField(o,0,"FIRReadback",mxCreateString(s.firReadback.c_str()));
    put(o,"ReadBlocks",double(snapshot.reads));put(o,"PushedBlocks",double(snapshot.pushes));put(o,"RxDroppedBlocks",double(snapshot.dropped));
    put(o,"TxRejectedBlocks",double(snapshot.rejected));put(o,"IdleBlocks",double(snapshot.idle));put(o,"EnqueuedBlocks",double(snapshot.queued));put(o,"CompletedDataBlocks",double(snapshot.completed));
    put(o,"RxQueueDepth",double(snapshot.rxQueueDepth));put(o,"TxQueueDepth",double(snapshot.txQueueDepth));put(o,"MaxRxQueueDepth",double(snapshot.maxRxDepth));put(o,"MaxTxQueueDepth",double(snapshot.maxTxDepth));
    put(o,"RxIOSeconds",snapshot.rxIOSeconds);put(o,"TxIOSeconds",snapshot.txIOSeconds);put(o,"MaxClippedFraction",snapshot.maxClipped);put(o,"MaxRailFraction",snapshot.maxRail);
    put(o,"ElapsedSeconds",snapshot.elapsedSeconds);put(o,"Running",!snapshot.stopping && snapshot.elapsedSeconds<s.maxSeconds);put(o,"HardwareOverflowAvailable",s.rxEnabled&&snapshot.rxFlags);put(o,"HardwareUnderflowAvailable",s.txEnabled&&snapshot.txFlags);
    put(o,"StatusPolls",double(snapshot.flagPolls));put(o,"RxOverflowIntervals",double(snapshot.rxOverflowIntervals));put(o,"TxUnderflowIntervals",double(snapshot.txUnderflowIntervals));put(o,"FirstIntervalRxOverflow",snapshot.firstRxOverflow);put(o,"FirstIntervalTxUnderflow",snapshot.firstTxUnderflow);put(o,"InitialRxOverflow",s.initialRxOverflow);put(o,"InitialTxUnderflow",s.initialTxUnderflow);
    put(o,"AppliedRxSampleRateHz",s.rxRate);put(o,"AppliedTxSampleRateHz",s.txRate);put(o,"AppliedRxFrequencyHz",s.rxFrequency);put(o,"AppliedTxFrequencyHz",s.txFrequency);put(o,"AppliedRxGainDb",s.rxGain);put(o,"AppliedTxGainDb",s.txGain);put(o,"AppliedRxBandwidthHz",s.rxBandwidth);put(o,"AppliedTxBandwidthHz",s.txBandwidth);mxSetField(o,0,"Model",mxCreateString(s.model.c_str()));
    mxSetField(o,0,"AppliedRxGainSource",mxCreateString(s.rxGainSource.c_str()));
    mxSetField(o,0,"Error",mxCreateString(snapshot.error.c_str()));mxSetField(o,0,"URI",mxCreateString(s.uri.c_str()));mxSetField(o,0,"Serial",mxCreateString(s.serial.c_str()));mxSetField(o,0,"Firmware",mxCreateString(s.firmware.c_str()));
    // Append policy fields after the legacy statistics schema, outside the I/O lock.
    const char* clippingFields[]={"RxClippingMode","RxRailFractionLimit","RxRailWindowSeconds",
        "RxRailWindowBlocks","RxRailBlocksToStop","RxSevereRailFractionLimit"};
    for(auto name:clippingFields)mxAddField(o,name);
    put(o,"RxClippingMode",s.observeRailClipping?2:s.sustainedRailClipping);put(o,"RxRailFractionLimit",s.railFractionLimit);
    put(o,"RxRailWindowSeconds",s.railWindowSeconds);put(o,"RxRailWindowBlocks",double(s.railWindowBlocks));
    put(o,"RxRailBlocksToStop",double(s.railBlocksToStop));put(o,"RxSevereRailFractionLimit",s.severeRailFractionLimit);
    putVector(o,"LastClippedFractionPerChannel",snapshot.lastClippedChannels);
    putVector(o,"LastRailFractionPerChannel",snapshot.lastRailChannels);
    putVector(o,"NearRailWarningBlocksPerChannel",snapshot.nearRailWarningBlocks);
    putVector(o,"RailWarningBlocksPerChannel",snapshot.railWarningBlocks);
    putVector(o,"RailHotBlocksPerChannel",snapshot.railHotBlocks);
    putVector(o,"MaxRailHotBlocksPerChannel",snapshot.maxRailHotBlocks);
    return o;
}
extern "C" void mexFunction(int nlhs,mxArray* plhs[],int nrhs,const mxArray* prhs[]) {
    bool readOnlyScan=false;
    try {
        require(nrhs>=1,"Command required");auto cmd=stringValue(prhs[0]);
        if(cmd=="probeUSB"){
            readOnlyScan=true;
            require(nrhs==3 && nlhs==1,"probeUSB requires USB URI, serial and one output");
            require(!session,"Stop the local transport before probing USB");
            auto uri=stringValue(prhs[1]),serial=stringValue(prhs[2]);
            require(uri.rfind("usb:",0)==0 && uri.size()>4,"Probe requires an explicit USB URI");
            require(!serial.empty() && std::all_of(serial.begin(),serial.end(),[](char c){
                return (c>='0' && c<='9') || (c>='a' && c<='f') || (c>='A' && c<='F');
            }),"Probe requires a hexadecimal serial");
            auto raw=iio_create_context_from_uri(uri.c_str());
            require(raw!=nullptr,"USB context did not open");
            std::unique_ptr<iio_context,decltype(&iio_context_destroy)> context(raw,&iio_context_destroy);
            require(iio_context_set_timeout(raw,2000)==0,"Cannot set probe timeout");
            const char* actual=iio_context_get_attr_value(raw,"hw_serial");
            // Verify identity before any device request. Never enable channels or buffers.
            require(actual!=nullptr,"USB probe context has no serial");
            const char* names[]={"Serial","ContextVersion","SampleRateHz"};
            plhs[0]=mxCreateStructMatrix(1,1,3,names);
            mxSetField(plhs[0],0,"Serial",mxCreateString(actual));
            mxSetField(plhs[0],0,"ContextVersion",mxCreateString(""));
            put(plhs[0],"SampleRateHz",std::numeric_limits<double>::quiet_NaN());
            if(serial!=actual)return;
            unsigned major=0,minor=0;char tag[9]={0};
            require(iio_context_get_version(raw,&major,&minor,tag)==0,"IIO version request failed");
            auto phy=iio_context_find_device(raw,"ad9361-phy");
            auto rx=phy?iio_device_find_channel(phy,"voltage0",false):nullptr;
            long long rate=0;
            require(rx && iio_channel_attr_read_longlong(rx,"sampling_frequency",&rate)>=0,
                "IIO read-only sample-rate request failed");
            auto version=std::to_string(major)+"."+std::to_string(minor)+" "+tag;
            mxDestroyArray(mxGetField(plhs[0],0,"ContextVersion"));
            mxSetField(plhs[0],0,"ContextVersion",mxCreateString(version.c_str()));
            mxDestroyArray(mxGetField(plhs[0],0,"SampleRateHz"));
            put(plhs[0],"SampleRateHz",double(rate));return;
        }
        if(cmd=="scanUSB"){
            readOnlyScan=true;
            require(nrhs==1 && nlhs==1,"scanUSB requires one output");
            require(!session,"Stop the local transport before USB discovery");
            auto raw=iio_create_scan_context("usb",0);require(raw!=nullptr,"USB scan unavailable");
            std::unique_ptr<iio_scan_context,decltype(&iio_scan_context_destroy)> scan(raw,&iio_scan_context_destroy);
            iio_context_info** rawList=nullptr;
            auto count=iio_scan_context_get_info_list(scan.get(),&rawList);
            std::unique_ptr<iio_context_info*,decltype(&iio_context_info_list_free)> list(rawList,&iio_context_info_list_free);
            require(count>=0,"USB discovery failed; check the local USB driver and libiio installation");
            const char* names[]={"Description","URI"};
            plhs[0]=mxCreateStructMatrix(1,static_cast<mwSize>(count),2,names);
            for(ptrdiff_t k=0;k<count;++k){
                auto description=iio_context_info_get_description(rawList[k]);auto uri=iio_context_info_get_uri(rawList[k]);
                mxSetField(plhs[0],k,"Description",mxCreateString(description?description:""));
                mxSetField(plhs[0],k,"URI",mxCreateString(uri?uri:""));
            }
            return;
        }
        if(cmd=="capabilities"){
            require(nrhs==1 && nlhs==1,"capabilities requires one output and no session");
            const char* names[]={"ChannelSchemaVersion","MaxChannelsPerDirection","IQLayout","MockLayouts","MinTxKernelBuffers","MaxTxKernelBuffers","DefaultTxKernelBuffers","LowLatencyBlockSamples","DefaultMinBlockSamples"};
            plhs[0]=mxCreateStructMatrix(1,1,9,names);
            mxAddField(plhs[0],"SupportsSerializedIO");put(plhs[0],"SupportsSerializedIO",1);
            mxAddField(plhs[0],"LowLatencyMaxTxKernelBuffers");put(plhs[0],"LowLatencyMaxTxKernelBuffers",8);
            mxAddField(plhs[0],"SupportsTXStartupPriming");put(plhs[0],"SupportsTXStartupPriming",1);
            mxAddField(plhs[0],"SupportsSustainedRXClipping");put(plhs[0],"SupportsSustainedRXClipping",1);
            mxAddField(plhs[0],"SupportsObserveRXClipping");put(plhs[0],"SupportsObserveRXClipping",1);
            mxAddField(plhs[0],"SupportsTXPermitFence");put(plhs[0],"SupportsTXPermitFence",1);
            mxAddField(plhs[0],"SupportsTxGapTrace");put(plhs[0],"SupportsTxGapTrace",1);
            mxAddField(plhs[0],"SupportsTxPushTrace");put(plhs[0],"SupportsTxPushTrace",1);
            mxAddField(plhs[0],"SupportsTxEnqueueTrace");put(plhs[0],"SupportsTxEnqueueTrace",1);
            put(plhs[0],"ChannelSchemaVersion",2);put(plhs[0],"MaxChannelsPerDirection",2);
            mxSetField(plhs[0],0,"IQLayout",mxCreateString("samples-by-channel"));
            mxSetField(plhs[0],0,"MockLayouts",mxCreateLogicalScalar(true));
            put(plhs[0],"MinTxKernelBuffers",1);put(plhs[0],"MaxTxKernelBuffers",4);
            put(plhs[0],"DefaultTxKernelBuffers",4);put(plhs[0],"LowLatencyBlockSamples",4096);
            put(plhs[0],"DefaultMinBlockSamples",8192);return;
        }
        if(cmd=="start"){require(nrhs==2 && nlhs==0,"start requires cfg and no output");start(prhs[1]);mexAtExit(shutdown);return;}
        if(cmd=="startCyclic"){require(nrhs==3 && nlhs==0,"startCyclic requires cfg, period and no output");start(prhs[1],prhs[2]);mexAtExit(shutdown);return;}
        require(session!=nullptr,"Transport is not active");
        if(cmd=="stats"){require(nlhs==1,"stats requires one output");plhs[0]=stats();return;}
        if(cmd=="fault"){require(nrhs==1 && nlhs==1,"fault requires one output after quiesce");plhs[0]=faultDiagnostics();return;}
        // Join I/O and release the radio while retaining captured RX blocks for draining.
        if(cmd=="quiesce"){require(nrhs==1 && nlhs<=1,"quiesce returns at most one output");session->stop();if(nlhs)plhs[0]=stats();return;}
        if(cmd=="stop"){require(nlhs<=1,"stop returns at most one output");session->stop();if(nlhs)plhs[0]=stats();shutdown();return;}
        if(cmd=="txfence"){
            require(nrhs==2 && nlhs==1,"txfence requires generation and one output");
            plhs[0]=txFence(permitGeneration(prhs[1],true));return;
        }
        if(cmd=="txpermit" || cmd=="txclose"){
            require(nrhs==2 && nlhs<=1,"TX permit command requires generation and at most one output");
            auto generation=permitGeneration(prhs[1]);auto& s=*session;bool accepted=false;
            {
                std::lock_guard<std::mutex> lock(s.mutex);
                require(s.txPermitMode,"TX permit mode is disabled");
                bool healthy=!s.stopping && s.error.empty() && seconds(s.started)<s.maxSeconds;
                if(cmd=="txpermit"){
                    accepted=healthy && generation>s.txPermitGeneration && s.txPermitDrainedLocked();
                    if(accepted){s.txPermitGeneration=generation;s.txPermitOpen=true;
                        s.txPermitBlocks=0;s.txPermitZeroPushes=0;s.txPermitTarget=s.queued;}
                }else{
                    accepted=healthy && generation==s.txPermitGeneration;
                    if(accepted && s.txPermitOpen){s.txPermitOpen=false;s.txPermitTarget=s.queued;s.txPermitZeroPushes=0;}
                }
            }
            if(nlhs)plhs[0]=mxCreateLogicalScalar(accepted);return;
        }
        if(cmd=="enqueue" || cmd=="enqueuePermit" || cmd=="enqueuePermitPair"){
            auto& s=*session;
            const bool trace=!s.enqueueTrace.rows.empty();
            const double begin=trace?txTick():0;
            const bool pair=cmd=="enqueuePermitPair", permitted=pair || cmd=="enqueuePermit";
            const bool tagged=trace && !permitted && nrhs==3;
            require(nrhs==((permitted || tagged)?3:2) && nlhs==1,"enqueue requires IQ, optional permit generation or trace tag and one output");
            auto a=prhs[1];
            require(!s.cyclic,"Cyclic TX period cannot be enqueued or replaced during capture");
            require(permitted==s.txPermitMode,"Use enqueuePermit only in TX permit mode; unguarded enqueue is disabled there");
            auto generation=permitted?permitGeneration(prhs[2]):0;
            const double* tag=nullptr;
            if(tagged){
                auto input=prhs[2];
                require(mxIsDouble(input) && !mxIsComplex(input) && !mxIsSparse(input) &&
                    mxGetNumberOfElements(input)==3,"Expected [sequence block hostTick] for TX enqueue trace");
                tag=mxGetPr(input);
                for(int i=0;i<3;++i)require(std::isfinite(tag[i]) && tag[i]>=0 && tag[i]==std::floor(tag[i]),
                    "Invalid TX enqueue trace tag");
                require(tag[1]>=1 && tag[1]<=6 && tag[2]<=begin,"Invalid TX block number or timestamp");
            }
            // Validate both halves before publishing either to the TX worker.
            const size_t count=pair?2:1;
            Block b,tail;b.iq=convertInput(a,count*s.blockSamples,s.peaks);
            if(pair){
                auto half=b.iq.size()/2;
                tail.iq.assign(b.iq.begin()+half,b.iq.end());b.iq.resize(half);
            }
            const double request=trace?txTick():0;
            std::lock_guard<std::mutex> g(s.mutex);
            const double locked=trace?txTick():0;
            const size_t depth=s.txQueue.size();
            bool accepted=!s.stopping && s.txEnabled && s.txQueue.size()+count<=s.txCapacity;
            if(permitted)accepted=accepted && s.error.empty() && seconds(s.started)<s.maxSeconds
                && s.txPermitOpen && generation==s.txPermitGeneration && s.txPermitBlocks+count<=s.txPermitMaxBlocks;
            if(accepted){b.index=s.queued+1;s.txQueue.push_back(std::move(b));
                if(pair){
                    tail.index=s.queued+2;
                    try{s.txQueue.push_back(std::move(tail));}
                    catch(...){s.txQueue.pop_back();throw;}
                }
                s.queued+=count;
                if(permitted){s.txPermitBlocks+=count;s.txPermitTarget=s.queued;s.txPermitZeroPushes=0;}
                s.maxTxDepth=std::max(s.maxTxDepth,s.txQueue.size());}else++s.rejected;
            const double commit=trace?txTick():0;
            plhs[0]=mxCreateLogicalScalar(accepted);
            if(trace){
                double tid=0;
#ifdef _WIN32
                tid=GetCurrentThreadId();
#endif
                s.enqueueTrace.record({tag?tag[0]:-1,tag?tag[1]:0,accepted?double(s.queued):0,
                    tag?tag[2]:begin,begin,request,locked,commit,txTick(),double(depth),
                    double(s.txQueue.size()),double(s.enqueueTrace.lastSelectedPush),tid});
            }
            return;
        }
        if(cmd=="read"){
            require(nlhs==2,"read returns IQ and block metadata");Block b;
            {std::lock_guard<std::mutex> g(session->mutex);if(!session->rxQueue.empty()){b=std::move(session->rxQueue.front());session->rxQueue.pop_front();}}
            size_t channels=session->rxChannels.size(),n=b.iq.size()/(2*channels);plhs[0]=mxCreateDoubleMatrix(n,channels,mxCOMPLEX);auto re=mxGetPr(plhs[0]),im=mxGetPi(plhs[0]);
            for(size_t c=0;c<channels;++c)for(size_t k=0;k<n;++k){re[k+c*n]=b.iq[2*(k*channels+c)]/2048.0;im[k+c*n]=b.iq[2*(k*channels+c)+1]/2048.0;}
            const char* f[]={"Index","ElapsedSeconds","ReadSeconds"};plhs[1]=mxCreateStructMatrix(1,1,3,f);put(plhs[1],"Index",double(b.index));put(plhs[1],"ElapsedSeconds",b.elapsed);put(plhs[1],"ReadSeconds",b.readSeconds);
            mxAddField(plhs[1],"ChannelSchemaVersion");put(plhs[1],"ChannelSchemaVersion",2);mxAddField(plhs[1],"SamplesPerChannel");put(plhs[1],"SamplesPerChannel",double(n));putVector(plhs[1],"Channels",session->rxChannels);
            if(session->cyclic){mxAddField(plhs[1],"OverflowAvailable");mxAddField(plhs[1],"Overflow");put(plhs[1],"OverflowAvailable",b.overflowAvailable);put(plhs[1],"Overflow",b.overflow);}return;
        }
        throw std::runtime_error("Unknown command");
    }catch(const std::exception& e){std::string message=e.what();if(!readOnlyScan)shutdown();mexErrMsgIdAndTxt("sdr:NativeTransport","%s",message.c_str());}
}
