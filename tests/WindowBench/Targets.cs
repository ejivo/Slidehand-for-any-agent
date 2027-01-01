using System;
using System.Globalization;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Forms.Integration;
using System.Windows.Media;
using F = System.Windows.Forms;

namespace WindowBench;

sealed class Painted(Item item, Action<string> report) : FrameworkElement
{
    public void UpdateItem(Item next) { item = next; InvalidateVisual(); }
    int hits;
    protected override void OnRender(DrawingContext dc)
    {
        var fill = hits % 2 == 1 ? Brushes.DarkCyan : item.Kind % 2 == 0 ? Brushes.MidnightBlue : Brushes.DarkSlateGray;
        dc.DrawRectangle(fill, null, new Rect(RenderSize));
        var label = new FormattedText(item.Text, CultureInfo.CurrentCulture, FlowDirection.LeftToRight,
            new Typeface("Microsoft YaHei UI"), 14, Brushes.White, VisualTreeHelper.GetDpi(this).PixelsPerDip);
        dc.DrawText(label, new Point((ActualWidth-label.Width)/2, (ActualHeight-label.Height)/2));
        dc.DrawRectangle(Brushes.Gold, null, new Rect(0, Math.Max(0,ActualHeight-3), ActualWidth*(item.Kind+1)/6, 3));
    }
    protected override void OnMouseDown(System.Windows.Input.MouseButtonEventArgs e)
    {
        Focus();
        hits++;
        report(e.ChangedButton.ToString());
        InvalidateVisual();
    }
    protected override void OnKeyDown(System.Windows.Input.KeyEventArgs e) => report(e.Key.ToString());
}

partial class Bench
{
    FrameworkElement Target(Item i)
    {
        void Log(string value) => Record(Array.Find(items, row => row.Id == i.Id) ?? i, value);
        if (i.Engine == 2) return new Painted(i, Log) { Focusable=true };
        if (i.Engine == 1)
        {
            F.Control c;
            switch (i.Kind)
            {
                case 0:
                    c = new F.Button { Text=i.Text };
                    c.Click += (_,_) => Log("click");
                    break;
                case 1:
                    var box = new F.CheckBox { Text=i.Text };
                    box.CheckedChanged += (_,_) => Log(box.Checked.ToString());
                    c = box;
                    break;
                case 2:
                    var edit = new F.TextBox { Text=i.Text };
                    edit.TextChanged += (_,_) => Log("length="+edit.Text.Length);
                    c = edit;
                    break;
                case 3:
                    var list = new F.ComboBox { DropDownStyle=F.ComboBoxStyle.DropDownList };
                    list.Items.AddRange([i.Text, "选项 B", "选项 C"]);
                    list.SelectedIndex = 0;
                    list.SelectedIndexChanged += (_,_) => Log("index="+list.SelectedIndex);
                    c = list;
                    break;
                case 4:
                    var range = new F.TrackBar { Maximum=100, Value=35 };
                    range.ValueChanged += (_,_) => Log("value="+range.Value);
                    c = range;
                    break;
                default:
                    var radio = new F.RadioButton { Text=i.Text };
                    radio.Click += (_,_) => Log("radio");
                    c = radio;
                    break;
            }
            c.AccessibleName = i.Text;
            c.Name = "native"+i.Id;
            return new WindowsFormsHost { Child=c, VerticalAlignment=VerticalAlignment.Center };
        }
        Control control;
        switch (i.Kind)
        {
            case 0:
                var b = new Button { Content=i.Text };
                b.Click += (_,_) => Log("click");
                control = b;
                break;
            case 1:
                var box = new CheckBox { Content=i.Text };
                box.Checked += (_,_) => Log("on");
                box.Unchecked += (_,_) => Log("off");
                control = box;
                break;
            case 2:
                var input = new TextBox { Text=i.Text, Padding=new Thickness(4) };
                input.TextChanged += (_,_) => Log("length="+input.Text.Length);
                control = input;
                break;
            case 3:
                var combo = new ComboBox { ItemsSource=new[]{i.Text,"选项 B","选项 C"}, SelectedIndex=0 };
                combo.SelectionChanged += (_,_) => Log("index="+combo.SelectedIndex);
                control = combo;
                break;
            case 4:
                var slider = new Slider { Maximum=100, Value=35 };
                slider.ValueChanged += (_,_) => Log("value="+(int)slider.Value);
                control = slider;
                break;
            default:
                var radio = new RadioButton { Content=i.Text, GroupName="tests" };
                radio.Click += (_,_) => Log("radio");
                control = radio;
                break;
        }
        control.VerticalAlignment = VerticalAlignment.Center;
        System.Windows.Automation.AutomationProperties.SetName(control, i.Text);
        System.Windows.Automation.AutomationProperties.SetAutomationId(control, "wpf"+i.Id);
        return control;
    }
}
