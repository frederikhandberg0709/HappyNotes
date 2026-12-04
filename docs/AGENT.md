# HappyNotes agent guidance

## Backward compatibility

Backward compatibility is not necessary until HappyNotes is released.

## Qt Quick tooltips

- Use the shared `ButtonTooltip` component for editor button tooltips. Pass the editor window as `hoverHost` so tooltips share the app's hover timing and dismissal behavior. [ButtonTooltip.qml](../prototypes/qt-editor/qml/ButtonTooltip.qml)
- Use the button's accessible name for the tooltip text and pass the actual key sequence as `shortcut` so the component renders platform-native shortcut notation.
- Set `aboveAnchor: true` for bottom-aligned controls such as the canvas zoom buttons.
