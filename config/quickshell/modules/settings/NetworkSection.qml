import QtQuick
import qs.components
import qs.services

Column {
    spacing: 6

    SectionTitle { text: "VPN" }

    SettingRow {
        setting: "vpnEnabled"
        label: "VPN integration"
        hint: "Show VPN controls in the bar and quick settings"

        Toggle {
            checked: Settings.vpnEnabled
            onToggled: Settings.vpnEnabled = !checked
        }
    }

    SectionTitle { text: "Internet speed" }

    SettingRow {
        setting: "speedProvider"
        label: "Speed test service"
        hint: "Speedtest requires speedtest-cli; Internetometer uses Yandex"

        Dropdown {
            current: Settings.speedProvider
            model: [
                { value: "speedtest", label: "Speedtest" },
                { value: "internetometer", label: "Internetometer" }
            ]
            onPicked: v => Settings.speedProvider = v
        }
    }
}
