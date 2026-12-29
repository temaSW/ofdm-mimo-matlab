// Bounded process-local libusb text sink. Never creates contexts or IQ buffers.
#include "mex.h"
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <algorithm>
#include <chrono>
#include <cstdio>
#include <cstring>
#include <deque>
#include <mutex>
#include <stdexcept>
#include <string>
#include <cstdint>
#include <limits>
#include <cmath>

using Clock=std::chrono::steady_clock;
struct Entry { double elapsed=0;int level=0;std::string message;
    double winCode=std::numeric_limits<double>::quiet_NaN(),bytes=std::numeric_limits<double>::quiet_NaN(); };
using LogCallback=void (__cdecl*)(void*,int,const char*);
using SetLogCallback=void (__cdecl*)(void*,LogCallback,int);
static std::mutex traceMutex;
static std::deque<Entry> entries,significant;
static constexpr size_t Capacity=1024,SignificantCapacity=64,MessageLimit=768;
static bool active=false,mock=false,frozen=false,installed=false;
static uint64_t observed=0,dropped=0,significantCount=0;
static Clock::time_point started;
static SetLogCallback setter=nullptr;
static void require(bool ok,const char* message){if(!ok)throw std::runtime_error(message);}
static std::string text(const mxArray* a){
    require(a && mxIsChar(a),"Expected character vector");auto p=mxArrayToString(a);
    require(p!=nullptr,"Could not allocate text");std::string value(p);mxFree(p);return value;
}
static void __cdecl capture(void*,int level,const char* message) noexcept {
    try {
        std::lock_guard<std::mutex> guard(traceMutex);
        if(!active || frozen)return;
        Entry entry;entry.elapsed=std::chrono::duration<double>(Clock::now()-started).count();
        entry.level=level;entry.message=message?std::string(message,std::min(std::strlen(message),MessageLimit)):"";
        auto position=entry.message.find("handling I/O completion with errcode ");
        unsigned code=0,size=0;
        if(position!=std::string::npos && std::sscanf(entry.message.c_str()+position,
                "handling I/O completion with errcode %u, size %u",&code,&size)==2){entry.winCode=code;entry.bytes=size;}
        ++observed;
        // Keep early significant messages independently from the rolling tail.
        if(level==1 || (entry.winCode==entry.winCode && entry.winCode!=0)){
            ++significantCount;if(significant.size()<SignificantCapacity)significant.push_back(entry);
        }
        if(entries.size()==Capacity){entries.pop_front();++dropped;}
        entries.push_back(std::move(entry));
    }catch(...){/* Logging must never fail or alter the transport. */}
}
static void detach(){
    if(installed && setter)setter(nullptr,nullptr,1);
    installed=false;setter=nullptr;
}
static void cleanup(){detach();std::lock_guard<std::mutex> guard(traceMutex);active=false;}
static void put(mxArray* target,const char* name,double value){mxSetField(target,0,name,mxCreateDoubleScalar(value));}
static mxArray* rows(const std::deque<Entry>& source){
    const char* names[]={"ElapsedSeconds","Level","Message","WindowsErrorCode","TransferredBytes"};
    auto out=mxCreateStructMatrix(1,source.size(),5,names);
    for(size_t k=0;k<source.size();++k){auto& entry=source[k];
        mxSetField(out,k,"ElapsedSeconds",mxCreateDoubleScalar(entry.elapsed));
        mxSetField(out,k,"Level",mxCreateDoubleScalar(entry.level));
        mxSetField(out,k,"Message",mxCreateString(entry.message.c_str()));
        mxSetField(out,k,"WindowsErrorCode",mxCreateDoubleScalar(entry.winCode));
        mxSetField(out,k,"TransferredBytes",mxCreateDoubleScalar(entry.bytes));
    }return out;
}
static mxArray* snapshot(){
    std::lock_guard<std::mutex> guard(traceMutex);
    const char* names[]={"SchemaVersion","Mock","CallbackInstalled","Frozen","ObservedMessages",
        "DroppedEntries","Capacity","SignificantCapacity","MessageLimitBytes","SignificantCount",
        "LogActivationVerified","HardwareTXRXStarted","Entries","SignificantEntries"};
    auto out=mxCreateStructMatrix(1,1,14,names);put(out,"SchemaVersion",1);put(out,"Mock",mock);
    put(out,"CallbackInstalled",installed);put(out,"Frozen",frozen);put(out,"ObservedMessages",double(observed));
    put(out,"DroppedEntries",double(dropped));put(out,"Capacity",Capacity);put(out,"SignificantCapacity",SignificantCapacity);
    put(out,"MessageLimitBytes",MessageLimit);put(out,"SignificantCount",double(significantCount));
    put(out,"LogActivationVerified",!mock && observed>0);put(out,"HardwareTXRXStarted",0);
    mxSetField(out,0,"Entries",rows(entries));mxSetField(out,0,"SignificantEntries",rows(significant));return out;
}
void mexFunction(int nlhs,mxArray* plhs[],int nrhs,const mxArray* prhs[]){
    try {
        require(nrhs>=1,"Command required");auto command=text(prhs[0]);
        if(command=="start"){
            require(nrhs==2 && nlhs==0,"start requires explicit mock flag and no output");
            require((mxIsLogical(prhs[1]) || mxIsDouble(prhs[1])) && !mxIsComplex(prhs[1]) && !mxIsSparse(prhs[1]) && mxGetNumberOfElements(prhs[1])==1,
                "Mock flag must be scalar logical or double");
            double flag=mxGetScalar(prhs[1]);require(flag==0 || flag==1,"Mock flag must be zero or one");
            require(!active,"Trace already active");
            mock=flag!=0;
            if(!mock){
                auto module=GetModuleHandleA("libusb-1.0.dll");
                require(module!=nullptr,"Load the native transport DLL before starting USB trace");
                setter=reinterpret_cast<SetLogCallback>(GetProcAddress(module,"libusb_set_log_cb"));
                require(setter!=nullptr,"Loaded libusb does not support a bounded global log callback");
            }
            {std::lock_guard<std::mutex> guard(traceMutex);entries.clear();significant.clear();
                observed=dropped=significantCount=0;frozen=false;started=Clock::now();active=true;}
            mexLock();mexAtExit(cleanup);
            if(!mock){setter(nullptr,capture,1);installed=true;}return;
        }
        if(command=="stop" && !active){
            require(nrhs==1 && nlhs<=1,"stop returns at most one output");
            if(nlhs)plhs[0]=snapshot();return;
        }
        require(active,"Trace is not active");
        if(command=="inject"){
            require(mock && nrhs==3 && nlhs==0,"Only a mock trace accepts injected messages");
            require(mxIsDouble(prhs[1]) && !mxIsComplex(prhs[1]) && !mxIsSparse(prhs[1]) && mxGetNumberOfElements(prhs[1])==1,"Expected numeric level");
            double level=mxGetScalar(prhs[1]);require(std::isfinite(level) && level>=0 && level<=4 && std::floor(level)==level,"Invalid log level");
            auto message=text(prhs[2]);capture(nullptr,int(level),message.c_str());return;
        }
        if(command=="freeze"){require(nrhs==1 && nlhs==0,"freeze returns no output");
            std::lock_guard<std::mutex> guard(traceMutex);frozen=true;return;}
        if(command=="snapshot"){require(nrhs==1 && nlhs==1,"snapshot requires one output");plhs[0]=snapshot();return;}
        if(command=="stop"){
            require(nrhs==1 && nlhs<=1,"stop returns at most one output");
            // Caller must stop/join all local libusb operations before detaching.
            if(nlhs)plhs[0]=snapshot();detach();
            {std::lock_guard<std::mutex> guard(traceMutex);active=false;}
            mexUnlock();return;
        }
        throw std::runtime_error("Unknown USB trace command");
    }catch(const std::exception& error){mexErrMsgIdAndTxt("sdr:NativeUSBTrace","%s",error.what());}
}
