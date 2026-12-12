using System.Windows;
using System.Numerics;
using System.Runtime.InteropServices;
using System.Windows.Interop;
using Windows.Media.Playback;
using Windows.UI;
using Windows.UI.Composition;

namespace ToddTV;

/// <summary>
/// Hosts a Windows.UI.Composition tree in a real child HWND and paints the
/// Windows MediaPlayer surface into that tree. No XAML Islands or external
/// media runtime are involved.
/// </summary>
public sealed class NativeVideoHost : HwndHost
{
    private const int WsChild = unchecked((int)0x40000000);
    private const int WsClipChildren = 0x02000000;

    private IntPtr _childWindow;
    private object? _dispatcherQueueController;
    private Compositor? _compositor;
    private ICompositionTarget? _target;
    private ContainerVisual? _root;
    private SpriteVisual? _videoVisual;
    private CompositionSurfaceBrush? _surfaceBrush;
    private MediaPlayerSurface? _playerSurface;
    private MediaPlayer? _pendingPlayer;
    private MediaPlayer? _surfacePlayer;
    private uint _surfaceWidth;
    private uint _surfaceHeight;

    internal void EnsureComposition()
    {
        if (_childWindow != IntPtr.Zero && _compositor is null)
            InitializeComposition();
    }

    internal void AttachPlayer(MediaPlayer player)
    {
        if (!ReferenceEquals(_pendingPlayer, player))
        {
            _pendingPlayer = player;
            ReleasePlayerSurface();
        }
        EnsureComposition();
    }

    internal void UpdatePlayerSurface(MediaPlayer player, uint naturalWidth, uint naturalHeight)
    {
        if (!ReferenceEquals(_pendingPlayer, player) ||
            naturalWidth == 0 ||
            naturalHeight == 0)
            return;

        EnsureComposition();
        if (_compositor is null || _videoVisual is null)
            return;

        if (ReferenceEquals(_surfacePlayer, player) &&
            _surfaceWidth == naturalWidth &&
            _surfaceHeight == naturalHeight)
            return;

        ReleasePlayerSurface();
        player.SetSurfaceSize(new Windows.Foundation.Size(naturalWidth, naturalHeight));
        _playerSurface = player.GetSurface(_compositor);
        _surfaceBrush = _compositor.CreateSurfaceBrush(_playerSurface.CompositionSurface);
        _surfaceBrush.Stretch = CompositionStretch.Uniform;
        _videoVisual.Brush = _surfaceBrush;
        _surfacePlayer = player;
        _surfaceWidth = naturalWidth;
        _surfaceHeight = naturalHeight;
    }

    internal void DetachPlayer()
    {
        _pendingPlayer = null;
        if (_videoVisual is not null)
            _videoVisual.Brush = null;
        ReleasePlayerSurface();
    }

    internal void SetPresentationVisible(bool visible)
    {
        // HwndHost synchronizes its child HWND with WPF visibility during layout.
        Visibility = visible ? Visibility.Visible : Visibility.Hidden;
    }

    protected override HandleRef BuildWindowCore(HandleRef hwndParent)
    {
        _childWindow = CreateWindowEx(
            0,
            "static",
            string.Empty,
            WsChild | WsClipChildren,
            0,
            0,
            1,
            1,
            hwndParent.Handle,
            IntPtr.Zero,
            IntPtr.Zero,
            IntPtr.Zero);

        if (_childWindow == IntPtr.Zero)
            throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());

        InitializeComposition();
        return new HandleRef(this, _childWindow);
    }

    protected override void DestroyWindowCore(HandleRef hwnd)
    {
        ReleaseComposition();
        if (hwnd.Handle != IntPtr.Zero)
            DestroyWindow(hwnd.Handle);
        _childWindow = IntPtr.Zero;
    }

    protected override void Dispose(bool disposing)
    {
        if (disposing)
            ReleaseComposition();
        base.Dispose(disposing);
    }

    private void InitializeComposition()
    {
        if (_compositor is not null || _childWindow == IntPtr.Zero)
            return;

        var options = new DispatcherQueueOptions
        {
            Size = Marshal.SizeOf(typeof(DispatcherQueueOptions)),
            ThreadType = DispatcherQueueThreadType.Current,
            ApartmentType = DispatcherQueueThreadApartmentType.Sta
        };
        var hr = CreateDispatcherQueueController(options, out _dispatcherQueueController);
        Marshal.ThrowExceptionForHR(hr);

        _compositor = new Compositor();
        var interop = (ICompositorDesktopInterop)(object)_compositor;
        interop.CreateDesktopWindowTarget(_childWindow, true, out var rawTarget);
        if (rawTarget == IntPtr.Zero)
            throw new InvalidOperationException("Windows Composition did not create a desktop target.");

        try
        {
            _target = (ICompositionTarget)Marshal.GetObjectForIUnknown(rawTarget);
        }
        finally
        {
            Marshal.Release(rawTarget);
        }

        _root = _compositor.CreateContainerVisual();
        _root.RelativeSizeAdjustment = Vector2.One;

        var background = _compositor.CreateSpriteVisual();
        background.RelativeSizeAdjustment = Vector2.One;
        background.Brush = _compositor.CreateColorBrush(Color.FromArgb(255, 9, 12, 13));
        _root.Children.InsertAtBottom(background);

        _videoVisual = _compositor.CreateSpriteVisual();
        _videoVisual.RelativeSizeAdjustment = Vector2.One;
        _root.Children.InsertAtTop(_videoVisual);
        _target.Root = _root;

        if (_pendingPlayer is not null)
            AttachPlayer(_pendingPlayer);
    }

    private void ReleasePlayerSurface()
    {
        _surfaceBrush?.Dispose();
        _surfaceBrush = null;
        _playerSurface?.Dispose();
        _playerSurface = null;
        _surfacePlayer = null;
        _surfaceWidth = 0;
        _surfaceHeight = 0;
    }

    private void ReleaseComposition()
    {
        DetachPlayer();
        if (_target is not null)
            _target.Root = null!;
        _videoVisual?.Dispose();
        _videoVisual = null;
        _root?.Dispose();
        _root = null;
        _target = null;
        _compositor?.Dispose();
        _compositor = null;
        _dispatcherQueueController = null;
    }

    [DllImport("coremessaging.dll", EntryPoint = "CreateDispatcherQueueController")]
    private static extern int CreateDispatcherQueueController(
        DispatcherQueueOptions options,
        [MarshalAs(UnmanagedType.IUnknown)] out object dispatcherQueueController);

    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern IntPtr CreateWindowEx(
        int exStyle,
        string className,
        string windowName,
        int style,
        int x,
        int y,
        int width,
        int height,
        IntPtr parent,
        IntPtr menu,
        IntPtr instance,
        IntPtr parameter);

    [DllImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool DestroyWindow(IntPtr window);

    [StructLayout(LayoutKind.Sequential)]
    private struct DispatcherQueueOptions
    {
        public int Size;
        public DispatcherQueueThreadType ThreadType;
        public DispatcherQueueThreadApartmentType ApartmentType;
    }

    private enum DispatcherQueueThreadType
    {
        Dedicated = 1,
        Current = 2
    }

    private enum DispatcherQueueThreadApartmentType
    {
        None = 0,
        AstA = 1,
        Sta = 2
    }

    [ComImport]
    [Guid("29E691FA-4567-4DCA-B319-D0F207EB6807")]
    [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface ICompositorDesktopInterop
    {
        void CreateDesktopWindowTarget(IntPtr hwndTarget, [MarshalAs(UnmanagedType.Bool)] bool isTopmost, out IntPtr result);
    }

    [ComImport]
    [Guid("A1BEA8BA-D726-4663-8129-6B5E7927FFA6")]
    [InterfaceType(ComInterfaceType.InterfaceIsIInspectable)]
    private interface ICompositionTarget
    {
        Visual Root { get; set; }
    }
}
