# HappyNotes agent guidance

## Backward compatibility

Backward compatibility is not necessary until HappyNotes is released.

## Qt Quick tooltips

- Use the shared `ButtonTooltip` component for editor button tooltips. Pass the editor window as `hoverHost` so tooltips share the app's hover timing and dismissal behavior. [ButtonTooltip.qml](../prototypes/qt-editor/qml/ButtonTooltip.qml)
- Use the button's accessible name for the tooltip text and pass the actual key sequence as `shortcut` so the component renders platform-native shortcut notation.
- Set `aboveAnchor: true` for bottom-aligned controls such as the canvas zoom buttons.

## UI design

- Keep the UI clean and minimalistic so the canvas and content stay in focus. Avoid cluttering toolbars with every possible action—secondary or less-frequent options can live in menus, context menus, or popovers rather than dedicated buttons.
- Favor translucency and blurred backgrounds for floating chrome, panels, menus, and overlays so surfaces feel lightweight and integrated with the content behind them.
- Use soft, subtle borders on container elements (floating sidebars, dialogs, panels, popovers, etc.) that smoothly increase in intensity on hover so containers stay quiet at rest while feeling tactile and responsive when approached.
- Give interactive controls (buttons, inputs, menu items, etc.) clear, subtle hover effects so they feel responsive and discoverable without adding visual noise at rest.
- Pay close attention to visual details: make sure icons are properly centered in buttons, spacing and padding are consistent, and alignment feels crisp across controls.
- Always include rubber-banding overscroll in vertical scroll views and scrollable panels so the app feels native and premium. In Qt Quick, pair `boundsBehavior: Flickable.StopAtBounds` with `SpanInspector.installOverscrollFilter(...)` (implemented in `EditorOverscrollFilter`) and set `OverlayScrollBar`'s `policy` to `ScrollBar.AlwaysOff` when content fits within the viewport so no scrollbar flashes during overscroll.
