using System.IO;
using System.Diagnostics;

using Dikyo.Windows;
using NAudio.Wave;
static void Require(bool result,string name)
{
    if(!result)throw new InvalidOperationException("FAIL: "+name);
    Console.WriteLine("PASS: "+name);
}
Require(TinyRecognizer.Render([new("Hola",false),new("mundo",false),new(".",true)])=="Hola mundo.","word rendering");
VocabularyEntry[] entries=[new("Tini A SR","TinyASR"),new("tiples","Typeless")];
Require(VocabularyRules.Apply(entries,"Tini A SR y tiples.")=="TinyASR y Typeless.","dictionary correction");
Require(VocabularyRules.Apply(entries,"xTini A SRz")=="xTini A SRz","whole phrase only");
Require(VocabularyRules.SuggestCorrection("Hola Tini ASR","Hola TinyASR")?.Spelling=="TinyASR","suggest correction");
Require(VocabularyRules.SuggestCorrection("Hola mundo","El clima está lluvioso") is null,"reject unrelated changes");
Require(VocabularyRules.Hints(entries).Contains("TinyASR"),"model context");
Require(InsertionTarget.Confirm("antes","antes hola","hola"),"verify actual insertion");
Require(!InsertionTarget.Confirm("hola","hola","hola"),"do not assume unchanged field success");
var scope=CorrectionScope.Make("Antes hola después","hola");
Require(scope?.Extract("Antes hello después")=="hello","capture only inserted fragment");
Require(scope?.Extract("Changed hello después") is null,"do not track unrelated text");
using var model=new TinyRecognizer(Path.Combine(AppContext.BaseDirectory,"Models"));
model.Warm();
Require(model.Transcribe(new float[16000*2],"es")=="","silence");
foreach(var (filename,language,expected) in new[]{("spanish.wav","es","hola"),("english.wav","en","hello")})
{
    using var wav=new WaveFileReader(Path.Combine(AppContext.BaseDirectory,"Fixtures",filename));
    Require(wav.WaveFormat.SampleRate==16000&&wav.WaveFormat.Channels==1,"fixture format: "+language);
    var provider=wav.ToSampleProvider();
    float[] buffer=new float[checked((int)wav.SampleCount)];
    int count=provider.Read(buffer,0,buffer.Length);
    string result=model.Transcribe(buffer[..count],language);
    Console.WriteLine("Transcript ("+language+"): "+result);
    Require(result.Contains(expected,StringComparison.OrdinalIgnoreCase),"real native recognition: "+language);
}

var fakeOutput=new FakeOutput(0.8f);
using(var duck=new OutputDucking(()=>fakeOutput,_=>fakeOutput,new FakeJournal()))
{
    duck.Begin(0.15f);
    Require(Math.Abs(fakeOutput.Volume-0.12f)<0.0001f,"reduce output relative to previous volume");
    duck.Begin(0.15f);
    Require(Math.Abs(fakeOutput.Volume-0.12f)<0.0001f,"avoid nested reduction");
    duck.End();
    Require(Math.Abs(fakeOutput.Volume-0.8f)<0.0001f,"restore previous output volume");
}
var manual=new FakeOutput(0.6f);
using(var duck=new OutputDucking(()=>manual,_=>manual,new FakeJournal()))
{
    duck.Begin(0.15f);
    manual.Volume=0.42f;
    duck.End();
    Require(Math.Abs(manual.Volume-0.42f)<0.0001f,"respect manual volume change");
}
using(var duck=new OutputDucking(()=>throw new InvalidOperationException("no output"),_=>throw new InvalidOperationException(),new FakeJournal()))
{
    duck.Begin(0.15f);
    duck.End();
    Require(true,"unsupported output does not prevent dictation");
}

var recoveryOutput=new FakeOutput(0.8f);
var journal=new FakeJournal();
using(var running=new OutputDucking(()=>recoveryOutput,_=>recoveryOutput,journal))
{
    recoveryOutput.BeforeWrite=()=>Require(journal.Record is not null,"write-ahead record persisted before output change");
    running.Begin(0.15f);
    recoveryOutput.BeforeWrite=null;
    var afterCrash=new FakeJournal { Record=journal.Record };
    using var reopened=new OutputDucking(()=>recoveryOutput,_=>recoveryOutput,afterCrash);
    Require(reopened.HasPendingRecovery,"restart detects pending volume recovery");
    reopened.Begin(0.15f);
    Require(Math.Abs(recoveryOutput.Volume-0.12f)<0.0001f,"no automatic restoration or nesting before user choice");
    Require(reopened.Recover(true)&&Math.Abs(recoveryOutput.Volume-0.8f)<0.0001f&&afterCrash.Record is null,"explicit restart restoration clears record");
}
var pendingRecord=new OutputDucking.Recovery("test",0.8f,0.12f);
var keep=new FakeOutput(0.12f);
using(var reopened=new OutputDucking(()=>keep,_=>keep,new FakeJournal { Record=pendingRecord }))
    Require(reopened.Recover(false)&&Math.Abs(keep.Volume-0.12f)<0.0001f,"keep choice does not restore volume");
var changed=new FakeOutput(0.42f);
using(var reopened=new OutputDucking(()=>changed,_=>changed,new FakeJournal { Record=pendingRecord }))
    Require(reopened.Recover(true)&&Math.Abs(changed.Volume-0.42f)<0.0001f,"restart respects manual level");
var wrong=new FakeOutput(0.12f) { Id="other" };
using(var reopened=new OutputDucking(()=>wrong,_=>wrong,new FakeJournal { Record=pendingRecord }))
    Require(!reopened.Recover(true)&&reopened.HasPendingRecovery&&Math.Abs(wrong.Volume-0.12f)<0.0001f,"different endpoint remains untouched");
var failure=new FakeOutput(0.8f);
var failedJournal=new FakeJournal { FailNext=true };
using(var failing=new OutputDucking(()=>failure,_=>failure,failedJournal))
{
    failing.Begin(0.15f);
    Require(Math.Abs(failure.Volume-0.8f)<0.0001f&&failedJournal.Record is null,"failed journal save prevents audio modification");
    failing.Begin(0.15f);
    failure.FailRestore=true;
    failing.End();
    Require(failing.HasPendingRecovery&&!failing.Recover(true),"failed restoration retains record");
    failure.FailRestore=false;
    Require(failing.Recover(true)&&Math.Abs(failure.Volume-0.8f)<0.0001f,"failed restore can be retried safely");
}

string recoveryDirectory=Path.Combine(Path.GetTempPath(),Guid.NewGuid().ToString());
try
{
    using(var file=new OutputDucking.FileVolumeJournal(recoveryDirectory))
    {
        file.Save(pendingRecord);
        using var locked=new OutputDucking.FileVolumeJournal(recoveryDirectory);
        bool blocked=false;
        try { locked.Save(null); } catch(IOException) { blocked=true; }
        Require(blocked&&file.Load()==pendingRecord,"file journal prevents concurrent owner overwrite");
    }
    using var reopened=new OutputDucking.FileVolumeJournal(recoveryDirectory);
    Require(reopened.Load()==pendingRecord,"file journal survives process reopening");
    var rounded=pendingRecord with { Lowered=0.1f };
    reopened.Save(rounded);
    Require(reopened.Load()==rounded,"atomic file replacement retains complete recovery record");
    reopened.Save(null);
    Require(reopened.Load() is null,"normal cleanup removes recovery record");
}
finally { Directory.Delete(recoveryDirectory,true); }

var roundedOutput=new FakeOutput(0.8f) { RoundDown=true, FailRestore=true };
var roundedJournal=new FakeJournal { FailOnSave=2 };
using(var roundedDucking=new OutputDucking(()=>roundedOutput,_=>roundedOutput,roundedJournal))
{
    roundedDucking.Begin(0.15f);
    Require(Math.Abs(roundedOutput.Volume-0.1f)<0.0001f&&roundedJournal.Record?.Lowered==0.1f,"rounded level retained when journal update and restoration transiently fail");
    roundedOutput.FailRestore=false;
    roundedDucking.End();
    Require(Math.Abs(roundedOutput.Volume-0.8f)<0.0001f&&roundedJournal.Record is null,"rounded level can be restored at normal stop");
}

var unexpected=new CaptureCompletion();
var captureFailure=new InvalidOperationException("microphone disconnected");
Require(unexpected.Complete(captureFailure),"unexpected capture stop is reported");
Require(ReferenceEquals(await unexpected.Task,captureFailure),"capture error is retained");
Require(!unexpected.Complete(captureFailure),"duplicate capture stop does not notify");
var requested=new CaptureCompletion();
requested.RequestStop();
Require(!requested.Complete(null) && requested.Task.IsCompletedSuccessfully,"normal stop completes without interruption");
Require(requested.Id!=unexpected.Id,"recording identity isolates stale callbacks");
var watching=new CaptureCompletion();
long now=Stopwatch.GetTimestamp();
watching.ReceivedFrames(now);
Require(!watching.MissingFrames(now+2*Stopwatch.Frequency),"normal PCM cadence");
Require(watching.MissingFrames(now+3*Stopwatch.Frequency),"missing PCM watchdog");
watching.ReceivedFrames(now+3*Stopwatch.Frequency);
Require(!watching.MissingFrames(now+4*Stopwatch.Frequency),"silent PCM buffers renew watchdog");

sealed class FakeOutput(float volume) : OutputDucking.IOutput
{
    private float current=volume;
    public string Id { get; set; }="test";
    public bool FailRestore { get; set; }
    public bool RoundDown { get; set; }
    public Action? BeforeWrite { get; set; }
    public float Volume { get=>current; set { if(FailRestore&&value>0.15f)throw new IOException(); BeforeWrite?.Invoke(); current=RoundDown&&value<0.15f?0.1f:value; } }
    public void Dispose() { }
}
sealed class FakeJournal : OutputDucking.IJournal
{
    public OutputDucking.Recovery? Record { get; set; }
    public bool FailNext { get; set; }
    public int? FailOnSave { get; set; }
    private int saves;
    public OutputDucking.Recovery? Load()=>Record;
    public void Save(OutputDucking.Recovery? record)
    {
        saves++;
        if(FailNext||saves==FailOnSave) { FailNext=false; throw new IOException(); }
        Record=record;
    }
    public void Dispose() { }
}
