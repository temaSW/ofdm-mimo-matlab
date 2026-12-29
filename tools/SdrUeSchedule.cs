// Windows x64 only. Compile with the .NET Framework 4 x64 csc.
// A separate kernel session, no ETL or stacks. Retain only the three owner TIDs.
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Threading;

namespace SdrDiagnostics {
public static class CoreMap {
    public static long Current() {
        using (var p=System.Diagnostics.Process.GetCurrentProcess()) return p.ProcessorAffinity.ToInt64();
    }
    public static void Set(long mask) {
        using (var p=System.Diagnostics.Process.GetCurrentProcess()) p.ProcessorAffinity=new IntPtr(mask);
        if (Current()!=mask) throw new InvalidOperationException("Process affinity readback failed.");
    }
    [DllImport("kernel32.dll")] static extern ushort GetActiveProcessorGroupCount();
    [DllImport("kernel32.dll",SetLastError=true)]
    static extern bool GetLogicalProcessorInformation(IntPtr buffer, ref uint bytes);
    public static long[] Masks() {
        if (IntPtr.Size!=8 || GetActiveProcessorGroupCount()!=1)
            throw new NotSupportedException("Expected a single Windows x64 processor group.");
        uint bytes=0;
        GetLogicalProcessorInformation(IntPtr.Zero,ref bytes);
        if (bytes==0) throw new Win32Exception(Marshal.GetLastWin32Error());
        IntPtr data=Marshal.AllocHGlobal(checked((int)bytes));
        try {
            if (!GetLogicalProcessorInformation(data,ref bytes))
                throw new Win32Exception(Marshal.GetLastWin32Error());
            // SYSTEM_LOGICAL_PROCESSOR_INFORMATION x64, RelationProcessorCore.
            var cores=new System.Collections.Generic.List<long>();
            for (int i=0;i+32<=bytes;i+=32)
                if (Marshal.ReadInt32(data,i+8)==0) cores.Add(Marshal.ReadInt64(data,i));
            cores.Sort();
            return cores.ToArray();
        } finally { Marshal.FreeHGlobal(data); }
    }
}

public sealed class UeSchedule : IDisposable {
    const string Api = "advapi32.dll";
    [DllImport("kernel32.dll")] public static extern int GetCurrentThreadId();
    [DllImport(Api,CharSet=CharSet.Unicode)] static extern uint StartTraceW(out ulong id,string name,ref Properties p);
    [DllImport(Api,CharSet=CharSet.Unicode)] static extern uint ControlTraceW(ulong id,string name,ref Properties p,uint op);
    [DllImport(Api,CharSet=CharSet.Unicode)] static extern ulong OpenTraceW(ref LogFile log);
    [DllImport(Api)] static extern uint ProcessTrace(ulong[] ids,uint count,IntPtr start,IntPtr end);
    [DllImport(Api)] static extern uint CloseTrace(ulong id);

    // EVENT_TRACE_PROPERTIES followed by space for the session name.
    [StructLayout(LayoutKind.Explicit,Size=1024)]
    struct Properties {
        [FieldOffset(0)] public uint Size;
        [FieldOffset(24)] public Guid Session;
        [FieldOffset(40)] public uint Clock;
        [FieldOffset(44)] public uint Flags;
        [FieldOffset(48)] public uint BufferKB;
        [FieldOffset(64)] public uint Mode;
        [FieldOffset(68)] public uint Flush;
        [FieldOffset(72)] public uint Enable;
        [FieldOffset(88)] public uint Lost;
        [FieldOffset(100)] public uint BufferLoss;
        [FieldOffset(116)] public uint NameOffset;
    }
    // EVENT_TRACE_LOGFILEW and EVENT_RECORD from evntrace.h / evntcons.h.
    [StructLayout(LayoutKind.Explicit,Size=448)]
    struct LogFile {
        [FieldOffset(8)] public IntPtr Name;
        [FieldOffset(28)] public uint Mode;
        [FieldOffset(424)] public IntPtr Callback;
    }
    [StructLayout(LayoutKind.Explicit,Size=112)]
    struct Record {
        [FieldOffset(16)] public long Tick;
        [FieldOffset(24)] public Guid Provider;
        [FieldOffset(45)] public byte Opcode;
        [FieldOffset(80)] public byte Processor;
        [FieldOffset(86)] public ushort Length;
        [FieldOffset(96)] public IntPtr Data;
    }
    delegate void Handler(ref Record r);
    static readonly Guid ThreadProvider=new Guid("3d6fa8d1-fe05-11d0-9dda-00c04fd7ba7c");
    readonly Handler callback;
    readonly Thread worker;
    readonly int a,b,bs;
    readonly double[] rows=new double[5*500000];
    int used;
    ulong session;
    ulong consumer=ulong.MaxValue;
    uint result;
    Properties p;
    public uint Lost {get; private set;}
    public uint BuffersLost {get; private set;}
    public int Dropped {get; private set;}

    public UeSchedule(int first,int second,int station) {
        if (IntPtr.Size!=8 || first<=0 || second<=0 || station<=0 || first==second ||
            first==station || second==station) throw new ArgumentException("Expected three Windows x64 thread IDs.");
        bs=station;
        a=first; b=second;
        callback=OnRecord;
        p.Size=1024; p.Session=Guid.NewGuid(); p.NameOffset=120;
        p.Clock=1; p.Flags=0x20000; // QPC, WNODE_FLAG_TRACED_GUID
        p.Mode=0x02000100; p.Flush=1; p.BufferKB=128; // system logger, real time
        p.Enable=0x810; // CSWITCH | DISPATCHER
        string name="SDR-UE-"+p.Session;
        uint error=StartTraceW(out session,name,ref p);
        if (error!=0) throw new Win32Exception((int)error);
        try {
            LogFile log=new LogFile();
            log.Mode=0x10001100; // event records, raw QPC ticks, real time
            log.Name=Marshal.StringToHGlobalUni(name);
            log.Callback=Marshal.GetFunctionPointerForDelegate(callback);
            try { consumer=OpenTraceW(ref log); }
            finally { Marshal.FreeHGlobal(log.Name); }
            if (consumer==ulong.MaxValue) throw new InvalidOperationException("OpenTrace failed.");
            worker=new Thread(delegate() { result=ProcessTrace(new ulong[]{consumer},1,IntPtr.Zero,IntPtr.Zero); });
            worker.IsBackground=true;
            worker.Start();
        } catch { Dispose(); throw; }
    }

    void Add(long tick,int id,int kind,int state,int cpu) {
        if (id!=a && id!=b && id!=bs) return;
        if (used==rows.Length) { Dropped++; return; }
        rows[used++]=tick; rows[used++]=id; rows[used++]=kind; rows[used++]=state; rows[used++]=cpu;
    }
    void OnRecord(ref Record r) {
        if (r.Provider!=ThreadProvider) return;
        if (r.Opcode==36 && r.Length>=16) {
            Add(r.Tick,Marshal.ReadInt32(r.Data,4),-1,Marshal.ReadByte(r.Data,14),r.Processor);
            Add(r.Tick,Marshal.ReadInt32(r.Data,0),1,0,r.Processor);
        } else if (r.Opcode==50 && r.Length>=4) {
            Add(r.Tick,Marshal.ReadInt32(r.Data),0,0,r.Processor);
        }
    }
    public double[] Finish() {
        Dispose();
        if (result!=0) throw new Win32Exception((int)result);
        double[] copy=new double[used];
        Array.Copy(rows,copy,used);
        return copy;
    }
    public void Dispose() {
        if (session==0) return;
        uint error=ControlTraceW(session,null,ref p,1);
        if (error!=0 && error!=4201) throw new Win32Exception((int)error);
        session=0; Lost=p.Lost; BuffersLost=p.BufferLoss;
        bool drained=worker==null || !worker.IsAlive || worker.Join(10000);
        if (consumer!=ulong.MaxValue) CloseTrace(consumer);
        GC.KeepAlive(callback);
        if (!drained) throw new TimeoutException("ETW consumer failed to drain.");
    }
}
}
