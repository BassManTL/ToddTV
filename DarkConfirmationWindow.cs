namespace ToddTV;

internal sealed class DarkConfirmationWindow : Window
{
    private DarkConfirmationWindow(Window owner, string title, string message, string confirmText, bool allowCancel)
    {
        Owner = owner;
        Title = title;
        Width = 470;
        SizeToContent = SizeToContent.Height;
        MinHeight = 190;
        WindowStartupLocation = WindowStartupLocation.CenterOwner;
        ShowInTaskbar = false;
        ResizeMode = ResizeMode.NoResize;
        Background = (System.Windows.Media.Brush)Application.Current.Resources["Canvas"];
        Foreground = (System.Windows.Media.Brush)Application.Current.Resources["Text"];

        var root = new Grid { Margin = new Thickness(22) };
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        root.Children.Add(new TextBlock
        {
            Text = message,
            TextWrapping = TextWrapping.Wrap,
            FontSize = 14,
            MaxWidth = 420
        });
        var buttons = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            HorizontalAlignment = HorizontalAlignment.Right,
            Margin = new Thickness(0, 22, 0, 0)
        };
        Grid.SetRow(buttons, 1);
        var confirm = new Button { Content = confirmText, MinWidth = 90, IsDefault = true };
        confirm.Click += (_, _) => { DialogResult = true; Close(); };
        buttons.Children.Add(confirm);
        if (allowCancel)
        {
            var cancel = new Button { Content = "Cancel", MinWidth = 86, Margin = new Thickness(8, 0, 0, 0), IsCancel = true };
            buttons.Children.Add(cancel);
        }
        root.Children.Add(buttons);
        Content = root;
    }

    protected override void OnSourceInitialized(EventArgs e)
    {
        base.OnSourceInitialized(e);
        MainWindow.ApplyDarkTitleBar(this);
    }

    public static bool Confirm(Window owner, string title, string message, string confirmText = "OK") =>
        new DarkConfirmationWindow(owner, title, message, confirmText, allowCancel: true).ShowDialog() == true;

    public static void Inform(Window owner, string title, string message) =>
        new DarkConfirmationWindow(owner, title, message, "OK", allowCancel: false).ShowDialog();
}
