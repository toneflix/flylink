using FlyyLink.Core;
using static FlyyLink.Core.Tests.BluetoothTestKit;

namespace FlyyLink.Core.Tests;

/// An iPhone's calls over the Hands-Free Profile.
public class HandsFreeTests
{
    [Fact]
    public async Task HandsFreeSetsUpAndReportsCalls()
    {
        var (phone, packets) = Listen();
        var sent = new List<string>();
        var calls = new HandsFreeCalls(phone, command => sent.Add(command.TrimEnd('\r'))) { CallerName = () => "Ada" };

        calls.Start();
        Assert.Equal("AT+BRSF=36", sent[^1]);
        calls.Receive("\r\n+BRSF: 871\r\n\r\nOK\r\n");
        Assert.Equal("AT+CIND=?", sent[^1]);
        calls.Receive("\r\n+CIND: (\"service\",(0,1)),(\"call\",(0,1)),(\"callsetup\",(0-3)),(\"battchg\",(0-5))\r\n\r\nOK\r\n");
        Assert.Equal("AT+CIND?", sent[^1]);
        calls.Receive("\r\n+CIND: 1,0,0,4\r\n\r\nOK\r\n");
        Assert.Equal("AT+CMER=3,0,0,1", sent[^1]);
        calls.Receive("\r\nOK\r\n");
        Assert.Equal("AT+CLIP=1", sent[^1]);
        Assert.False(calls.IsReady);
        calls.Receive("\r\nOK\r\n");
        Assert.True(calls.IsReady);
        Assert.Equal("AT+CLCC", sent[^1]);
        calls.Receive("\r\nOK\r\n");

        calls.Receive("\r\n+CIEV: 3,1\r\n\r\nRING\r\n\r\n+CLIP: \"+15551234\",145\r\n");
        Assert.Equal(new Call.State(CallEvent.Ringing, "", "Ada"), Call.StateOf(await packets.Next()));
        Assert.Equal(new Call.State(CallEvent.Ringing, "+15551234", "Ada"), Call.StateOf(await packets.Next()));

        // A repeated RING changes nothing.
        calls.Receive("\r\nRING\r\n\r\n+CLIP: \"+15551234\",145\r\n");

        Assert.True(calls.Handle(Call.Answer()));
        Assert.Equal("ATA", sent[^1]);
        calls.Receive("\r\nOK\r\n\r\n+CIEV: 2,1\r\n");
        Assert.Equal(CallEvent.Talking, Call.StateOf(await packets.Next())?.Event);
        calls.Receive("\r\n+CIEV: 3,0\r\n");
        Assert.Equal(CallEvent.Talking, Call.StateOf(await packets.Next())?.Event);

        Assert.True(calls.Handle(Call.HangUp()));
        Assert.Equal("AT+CHUP", sent[^1]);
        calls.Receive("\r\nOK\r\n\r\n+CIEV: 2,0\r\n");
        Assert.True(Call.StateOf(await packets.Next())?.Ended);

        Assert.True(calls.Handle(Call.Dial("+1 (555) 000")));
        Assert.Equal("ATD+1555000;", sent[^1]);
        Assert.False(calls.Handle(Call.Mute(true)));
    }

    [Fact]
    public async Task CallsThePhoneCantPlaceEnd()
    {
        var (phone, packets) = Listen();
        var sent = new List<string>();
        var calls = new HandsFreeCalls(phone, command => sent.Add(command.TrimEnd('\r')));
        phone.Add(calls);

        // Not set up yet, so nothing handles the call.
        Assert.True(packets.Device!.Send(Call.Dial("+1555")));
        Assert.True(Call.StateOf(await packets.Next())?.Ended);

        calls.Start();
        calls.Receive("\r\nOK\r\n\r\n+CIND: (\"call\",(0,1)),(\"callsetup\",(0-3))\r\nOK\r\n\r\n+CIND: 0,0\r\nOK\r\n\r\nOK\r\n\r\nOK\r\n");
        Assert.True(calls.IsReady);

        Assert.True(calls.Handle(Call.Dial("+1555")));
        calls.Receive("\r\nERROR\r\n");
        Assert.True(Call.StateOf(await packets.Next())?.Ended);
    }

    [Fact]
    public void CallerIdKeepsCommasInNames()
    {
        Assert.Equal(["+1555", "145", "", "", "Doe, John"], HandsFreeCalls.Fields("\"+1555\",145,,,\"Doe, John\""));
    }
}
