using FlyyLink.Icons;
using FlyyLink.Model;
using Microsoft.UI.Text;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Windows.Foundation;
using Windows.Graphics;
using static FlyyLink.Shell.NativeMethods;

namespace FlyyLink.Views;

/// The window a share opens when no paired device is connected: the devices nearby to send it to, and how it goes.
public sealed class ShareWindow : Window
{
    private const int CardWidth = 360;

    private static readonly HashSet<string> ImageExtensions = [".jpg", ".jpeg", ".png", ".gif", ".webp", ".heic", ".heif"];

    private readonly AppModel model;
    private readonly IntPtr hwnd;
    private readonly StackPanel root = new() { Spacing = 16, Padding = new Thickness(24, 40, 24, 24) };
    private readonly LucideIcon icon = new() { Size = 16, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
    private readonly TextBlock title = new() { FontSize = 14, FontWeight = FontWeights.SemiBold, TextTrimming = TextTrimming.CharacterEllipsis, VerticalAlignment = VerticalAlignment.Center };
    private readonly StackPanel rows = new() { Spacing = 6 };
    private readonly StackPanel searching = new() { Spacing = 8, Padding = new Thickness(0, 8, 0, 8) };
    private AppModel.PendingShare share = new([], null);
    private string? sentTo;
    private bool isDone;
    private int shown;
    private DateTimeOffset shownAt;

    /// A FlyyDrop went out and its owner hasn't answered yet.
    private bool isAsking;

    /// How long a paired device that connects still gets the share on its own, as it did before this window.
    private static readonly TimeSpan AutoSendWindow = TimeSpan.FromSeconds(10);

    public ShareWindow(AppModel model)
    {
        this.model = model;
        Title = "Send with FlyyLink";
        SystemBackdrop = new MicaBackdrop();
        ExtendsContentIntoTitleBar = true;

        hwnd = WinRT.Interop.WindowNative.GetWindowHandle(this);
        AppWindow.SetIcon(AppPaths.WindowIcon);
        AppWindow.Closing += (_, args) =>
        {
            args.Cancel = true;
            Cancel();
        };

        var presenter = OverlappedPresenter.Create();
        presenter.IsResizable = false;
        presenter.IsMaximizable = false;
        presenter.IsMinimizable = false;
        presenter.IsAlwaysOnTop = true;
        AppWindow.SetPresenter(presenter);

        icon.SetValue(Control.ForegroundProperty, RequestWindow.Resource("FlyyLinkAccentBrush"));
        title.SetValue(TextBlock.ForegroundProperty, RequestWindow.Resource("FlyyLinkTextBrush"));

        var tile = new Border { Width = 40, Height = 40, CornerRadius = new CornerRadius(10), Child = icon };
        tile.SetValue(Border.BackgroundProperty, RequestWindow.Resource("FlyyLinkTintBrush"));
        var summary = new Grid { ColumnSpacing = 12 };
        summary.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        summary.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        Grid.SetColumn(title, 1);
        summary.Children.Add(tile);
        summary.Children.Add(title);

        var looking = new TextBlock { Text = "Looking for devices nearby…", FontWeight = FontWeights.SemiBold, HorizontalAlignment = HorizontalAlignment.Center };
        var hint = new TextBlock
        {
            Text = "Open FlyyLink on the other device and keep it on the same Wi-Fi.",
            Style = (Style)RequestWindow.Resource("FlyyLinkCaption"),
            TextAlignment = TextAlignment.Center,
            TextWrapping = TextWrapping.Wrap,
        };
        searching.Children.Add(new ProgressRing { IsActive = true, Width = 28, Height = 28 });
        searching.Children.Add(looking);
        searching.Children.Add(hint);

        var cancel = RequestWindow.Pill("Cancel", false);
        cancel.HorizontalAlignment = HorizontalAlignment.Stretch;
        cancel.Click += (_, _) => Cancel();

        root.Children.Add(summary);
        root.Children.Add(searching);
        root.Children.Add(rows);
        root.Children.Add(cancel);
        Content = root;

        model.PropertyChanged += (_, args) =>
        {
            if (args.PropertyName == nameof(AppModel.Devices) && AppWindow.IsVisible) Update();
        };
    }

    /// Shows the share and the devices it can go to, in front of everything.
    public void Present(AppModel.PendingShare pending)
    {
        StopAsking();
        share = pending;
        sentTo = null;
        isDone = false;
        shown++;
        shownAt = DateTimeOffset.Now;

        icon.Icon = share.Files.Count == 0 ? Lucide.Link : IsImages ? Lucide.Image : Lucide.File;
        title.Text = Summary;
        Update();

        var scale = GetDpiForWindow(hwnd) / 96.0;
        var work = DisplayArea.Primary.WorkArea;
        var (width, height) = Measure(scale);

        AppWindow.MoveAndResize(new RectInt32(work.X + (work.Width - width) / 2, work.Y + (work.Height - height) / 2, width, height));
        AppWindow.Show(true);
        Activate();
        SetForegroundWindow(hwnd);
    }

    private bool IsImages => share.Files.Count > 0 && share.Files.All(path => ImageExtensions.Contains(Path.GetExtension(path).ToLowerInvariant()));

    /// "report.pdf", "3 photos" or the link itself.
    private string Summary => share.Files.Count switch
    {
        1 => Path.GetFileName(share.Files[0]),
        > 1 => $"{share.Files.Count} {(IsImages ? "photos" : "files")}",
        _ => share.Text?.Split('\n').FirstOrDefault() ?? "",
    };

    /// Paired devices that are connected, then devices nearby that take FlyyDrops.
    private List<DeviceState> Targets => model.Devices.Where(d => d.IsPaired).Concat(model.Devices.Where(d => d.ShowsFlyyDrop)).ToList();

    private void Update()
    {
        var targets = Targets;
        searching.Visibility = targets.Count == 0 ? Visibility.Visible : Visibility.Collapsed;

        rows.Children.Clear();
        if (targets.Count > 0) rows.Children.Add(new TextBlock { Text = "SEND TO", Style = (Style)RequestWindow.Resource("FlyyLinkSectionHeader") });
        foreach (var device in targets) rows.Children.Add(Row(device));

        FollowFlyyDrop(targets);
        SendToPairedIfJustConnected(targets);

        if (AppWindow.IsVisible)
        {
            var (width, height) = Measure(GetDpiForWindow(hwnd) / 96.0);
            AppWindow.Resize(new SizeInt32(width, height));
        }
    }

    private Button Row(DeviceState device)
    {
        var picked = sentTo == device.Id;
        var outgoing = picked ? device.Outgoing : null;

        var name = new TextBlock { Text = device.Name, FontSize = 13, FontWeight = FontWeights.SemiBold, TextTrimming = TextTrimming.CharacterEllipsis };
        var status = new TextBlock { Text = Status(device, picked, outgoing), Style = (Style)RequestWindow.Resource("FlyyLinkCaption"), TextTrimming = TextTrimming.CharacterEllipsis };
        var text = new StackPanel { Spacing = 1, VerticalAlignment = VerticalAlignment.Center, Children = { name, status } };

        var art = new DeviceArt { Type = device.Type, ArtWidth = 20, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
        var artBox = new Grid { Width = 36, Height = 36, Children = { art } };

        var grid = new Grid { ColumnSpacing = 12 };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var trailing = Trailing(device, picked, outgoing);
        Grid.SetColumn(text, 1);
        Grid.SetColumn(trailing, 2);
        grid.Children.Add(artBox);
        grid.Children.Add(text);
        grid.Children.Add(trailing);

        var row = new Button { Content = grid, Style = (Style)RequestWindow.Resource("FlyyLinkTileButton") };
        row.Click += (_, _) => Pick(device);

        return row;
    }

    private static string Status(DeviceState device, bool picked, FlyyDropSend? outgoing) =>
        outgoing?.Status ?? (device.IsPaired ? (picked ? "Sent" : "Paired") : "They'll be asked to accept");

    private FrameworkElement Trailing(DeviceState device, bool picked, FlyyDropSend? outgoing)
    {
        switch (outgoing?.Stage)
        {
            case FlyyDropStage.Waiting:
                var stop = new Button { Content = Glyph(Lucide.X, 12, "FlyyLinkSubBrush"), Style = (Style)RequestWindow.Resource("FlyyLinkPlainButton") };
                ToolTipService.SetToolTip(stop, "Stop asking");
                stop.Click += (_, _) => model.CancelFlyyDrop(device.Id);
                return stop;
            case FlyyDropStage.Sending:
                return new ProgressRing { IsActive = true, IsIndeterminate = false, Value = device.FlyyDropPercent, Width = 20, Height = 20 };
            case FlyyDropStage.Sent:
                return Glyph(Lucide.CircleCheck, 16, "FlyyLinkOkBrush");
            case FlyyDropStage.Declined or FlyyDropStage.NoAnswer or FlyyDropStage.Failed:
                return Glyph(Lucide.CircleX, 16, "FlyyLinkWarnBrush");
        }

        if (device.IsPaired && picked) return Glyph(Lucide.CircleCheck, 16, "FlyyLinkOkBrush");

        var badge = new Border { Width = 30, Height = 28, CornerRadius = new CornerRadius(8), Child = Glyph(device.IsPaired ? Lucide.Send : Lucide.Radar, 14, "FlyyLinkAccentStrongBrush") };
        badge.SetValue(Border.BackgroundProperty, RequestWindow.Resource("FlyyLinkTintBrush"));

        return badge;
    }

    private static LucideIcon Glyph(Lucide lucide, double size, string brush)
    {
        var glyph = new LucideIcon { Icon = lucide, Size = size, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
        glyph.SetValue(Control.ForegroundProperty, RequestWindow.Resource(brush));

        return glyph;
    }

    /// Sends to the device picked. One request at a time; a declined FlyyDrop leaves the others to try.
    private void Pick(DeviceState device)
    {
        if (isDone || isAsking) return;

        sentTo = device.Id;
        isAsking = !device.IsPaired;
        model.Send(share, device.Id);
        Update();

        if (device.IsPaired) CloseSoon();
    }

    /// Closes once the FlyyDrop went through. A decline leaves the window up to try another device.
    private void FollowFlyyDrop(List<DeviceState> targets)
    {
        if (!isAsking || targets.FirstOrDefault(d => d.Id == sentTo)?.Outgoing is not { IsFinished: true } outgoing) return;

        isAsking = false;
        if (outgoing.Stage == FlyyDropStage.Sent) CloseSoon();
    }

    /// A paired device that connects soon after the share opened takes it, as if it had been there all along.
    private void SendToPairedIfJustConnected(List<DeviceState> targets)
    {
        if (sentTo is not null || DateTimeOffset.Now - shownAt >= AutoSendWindow) return;

        var paired = model.Focused is { IsPaired: true } focused ? focused : targets.FirstOrDefault(d => d.IsPaired);
        if (paired is not null) Pick(paired);
    }

    private void StopAsking()
    {
        if (isAsking && sentTo is string id) model.CancelFlyyDrop(id);

        isAsking = false;
    }

    private void Cancel()
    {
        StopAsking();
        sentTo = null;
        AppWindow.Hide();
    }

    private async void CloseSoon()
    {
        if (isDone) return;

        isDone = true;
        var showing = shown;
        await Task.Delay(1200);

        if (shown == showing) AppWindow.Hide();
    }

    private (int Width, int Height) Measure(double scale)
    {
        root.Measure(new Size(CardWidth, double.PositiveInfinity));

        return ((int)(CardWidth * scale), (int)(root.DesiredSize.Height * scale));
    }
}
