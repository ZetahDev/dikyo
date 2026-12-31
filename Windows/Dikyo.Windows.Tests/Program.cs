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

var gesture=new ShortcutGesture();
Require(!new UserSettings().HoldToRecord,"existing installations default to toggle");
Require(gesture.Press(ShortcutBehavior.Toggle,true,true)==ShortcutAction.Toggle,"toggle starts on press");
Require(gesture.Press(ShortcutBehavior.Toggle,false,true)==ShortcutAction.None,"repeat cannot toggle");
Require(gesture.Release(false)==ShortcutAction.None,"toggle ignores release");
Require(gesture.Press(ShortcutBehavior.Toggle,false,true)==ShortcutAction.Toggle,"toggle stops on next press");
gesture.Release(false);
Require(gesture.Press(ShortcutBehavior.Hold,true,true)==ShortcutAction.Begin,"hold begins when primary key down");
Require(gesture.Release(true)==ShortcutAction.None,"modifier release alone leaves hold active");
Require(gesture.Press(ShortcutBehavior.Hold,false,true)==ShortcutAction.None,"hold ignores repeat");
Require(gesture.Release(false)==ShortcutAction.End,"hold ends once on primary release");
Require(gesture.Release(false)==ShortcutAction.None,"duplicate release ignored");
Require(gesture.Press(ShortcutBehavior.Hold,false,true)==ShortcutAction.None,"hold cannot begin while busy");
Require(gesture.Release(false)==ShortcutAction.None,"busy press has no release action");
Require(gesture.Press(ShortcutBehavior.Hold,true,false)==ShortcutAction.None,"already released hotkey cannot begin");
Require(gesture.Release(false)==ShortcutAction.None,"quick tap has no late release action");
Require(gesture.Press(ShortcutBehavior.Hold,true,true)==ShortcutAction.Begin,"hold can begin again");
gesture.SessionEnded();
Require(gesture.Press(ShortcutBehavior.Hold,true,true)==ShortcutAction.None,"Esc or timeout suppresses held repeat");
Require(gesture.Release(false)==ShortcutAction.None,"cancelled recording ignores late key-up");
Require(gesture.Press(ShortcutBehavior.Hold,true,true)==ShortcutAction.Begin,"release re-arms hold");
Require(gesture.CancelHold()==ShortcutAction.Cancel,"behavior change or suspend cancels active hold");
Require(gesture.Press(ShortcutBehavior.Toggle,true,true)==ShortcutAction.None,"mode change cannot restart held key");
Require(gesture.Reset()==ShortcutAction.None,"reset does not cancel twice");
gesture.SuppressPress();
Require(gesture.Press(ShortcutBehavior.Hold,true,true)==ShortcutAction.None,"rebinding while pressed cannot start capture");
Require(gesture.Release(false)==ShortcutAction.None,"rebind release is ignored");
Require(gesture.Press(ShortcutBehavior.Hold,true,true)==ShortcutAction.Begin,"rebind allows next physical press");
Require(gesture.Reset()==ShortcutAction.Cancel,"reset cancels owned hold");
Require(gesture.Release(false)==ShortcutAction.None,"reset ignores late release");

sealed class FakeOutput(float volume) : OutputDucking.IOutput
{
    public float Volume { get; set; }=volume;
    public void Dispose() { }
}
