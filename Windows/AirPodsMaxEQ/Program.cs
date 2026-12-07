namespace AirPodsMaxEQ;

static class Program
{
    [STAThread]
    static void Main(string[] args)
    {
        using var mutex = new Mutex(true, "AirPodsMaxEQ.SingleInstance", out bool first);
        if (!first)
        {
            MessageBox.Show("AirPods Max EQ is already running (check the system tray).", "AirPods Max EQ");
            return;
        }
        ApplicationConfiguration.Initialize();
        Application.Run(new MainForm(args.Contains("--minimized", StringComparer.OrdinalIgnoreCase)));
    }
}
