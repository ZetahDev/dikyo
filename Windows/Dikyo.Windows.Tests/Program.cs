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
using(var duck=new OutputDucking(()=>fakeOutput))
{
    duck.Begin(0.15f);
    Require(Math.Abs(fakeOutput.Volume-0.12f)<0.0001f,"reduce output relative to previous volume");
    duck.Begin(0.15f);
    Require(Math.Abs(fakeOutput.Volume-0.12f)<0.0001f,"avoid nested reduction");
    duck.End();
    Require(Math.Abs(fakeOutput.Volume-0.8f)<0.0001f,"restore previous output volume");
}
var manual=new FakeOutput(0.6f);
using(var duck=new OutputDucking(()=>manual))
{
    duck.Begin(0.15f);
    manual.Volume=0.42f;
    duck.End();
    Require(Math.Abs(manual.Volume-0.42f)<0.0001f,"respect manual volume change");
}
using(var duck=new OutputDucking(()=>throw new InvalidOperationException("no output")))
{
    duck.Begin(0.15f);
    duck.End();
    Require(true,"unsupported output does not prevent dictation");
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

var historyFolder=Path.Combine(Path.GetTempPath(),"dikyo-history-test-"+Guid.NewGuid());
var historyFile=Path.Combine(historyFolder,"history.json");
try
{
    var timestamp=DateTimeOffset.UtcNow;
    var history=new HistoryStore(false,7,historyFile,()=>timestamp);
    Require(history.Begin(true) is null && !File.Exists(historyFile),"history off by default");
    history.SetEnabled(true);
    history.SetRetention(1);
    var ticket=history.Begin(true);
    Require(history.Begin(false) is null,"unknown/secure editor rejected");
    history.Record("Mi contraseña es secreta",ticket,true);
    history.Record("No guardar",ticket,false);
    history.Record("",ticket,true);
    history.Record("Código OTP 123456",ticket,true);
    history.Record("123456",ticket,true);
    history.Record(new string('a',16385),ticket,true);
    Require(history.Entries.Count==0,"private, blank and oversized dictation omitted");
    history.Record("Abrir reunión",ticket,true);
    timestamp=timestamp.AddHours(12);
    history.Record("Cerrar REUNIÓN",ticket,true);
    Require(history.Search("reunión").Count==2,"case-insensitive history search");
    Require(new HistoryStore(true,1,historyFile,()=>timestamp).Entries.Count==2,"history persists locally");
    timestamp=timestamp.AddHours(12).AddSeconds(1);
    history.Prune();
    Require(history.Entries.Count==1 && history.Entries[0].Text=="Cerrar REUNIÓN","expired dictation removed");
    history.Remove(history.Entries[0].Id);
    Require(!File.Exists(historyFile),"delete last entry removes file");
    for(int i=0;i<205;i++) history.Record("dictado",ticket,true);
    Require(history.Entries.Count==200,"bounded history count");
    history.Clear();
    for(int i=0;i<100;i++) history.Record(new string('a',12000),ticket,true);
    Require(history.Entries.Count<100 && new FileInfo(historyFile).Length<=HistoryStore.MaxBytes,"bounded history bytes");
    history.SetEnabled(false);
    Require(history.Entries.Count==0 && !File.Exists(historyFile),"disabling deletes history");
    history.SetEnabled(true);
    history.Record("Consentimiento anterior",ticket,true);
    Require(history.Entries.Count==0,"stale permission cannot record");
    Directory.CreateDirectory(historyFolder);
    File.WriteAllText(historyFile,"invalid-json");
    var reloaded=new HistoryStore(true,1,historyFile,()=>timestamp);
    Require(reloaded.Entries.Count==0 && !File.Exists(historyFile),"bad history removed");
}
finally { if(Directory.Exists(historyFolder)) Directory.Delete(historyFolder,true); }

sealed class FakeOutput(float volume) : OutputDucking.IOutput
{
    public float Volume { get; set; }=volume;
    public void Dispose() { }
}
