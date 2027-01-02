using System;
using System.Threading;
using System.Windows.Automation;

// UIA calls these handlers outside the PowerShell runspace. Only wake the worker.
public sealed class WebChangeSignal : IDisposable
{
    readonly AutomationElement root;
    readonly AutoResetEvent changed = new AutoResetEvent(false);
    readonly StructureChangedEventHandler structure;
    readonly AutomationPropertyChangedEventHandler property;
    bool structureAdded, propertyAdded;

    public WebChangeSignal(AutomationElement window)
    {
        root = window;
        structure = (_, __) => Signal();
        property = (_, __) => Signal();
        try
        {
            Automation.AddStructureChangedEventHandler(root, TreeScope.Subtree, structure);
            structureAdded = true;
            Automation.AddAutomationPropertyChangedEventHandler(root, TreeScope.Subtree, property,
                AutomationElement.NameProperty, AutomationElement.IsEnabledProperty,
                AutomationElement.IsOffscreenProperty);
            propertyAdded = true;
        }
        catch
        {
            Dispose();
            throw;
        }
    }

    void Signal()
    {
        try { changed.Set(); }
        catch (ObjectDisposedException) { } // A queued notification outlived the subscription.
    }

    public bool Wait(int ms) => changed.WaitOne(ms);

    public void Dispose()
    {
        try
        {
            if (propertyAdded) Automation.RemoveAutomationPropertyChangedEventHandler(root, property);
        }
        finally
        {
            try
            {
                if (structureAdded) Automation.RemoveStructureChangedEventHandler(root, structure);
            }
            finally { changed.Dispose(); }
        }
    }
}
