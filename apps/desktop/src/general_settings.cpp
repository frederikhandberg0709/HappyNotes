#include "general_settings.h"

#include <QDir>
#include <QFileInfo>
#include <QtQml/qqml.h>

namespace {

constexpr auto autoSaveKey = "saving/autoSave";
constexpr auto mediaFolderModeKey = "media/folderMode";
constexpr auto mediaFolderPathKey = "media/folderPath";
constexpr auto defaultMediaFolderPathValue = "Media";
constexpr auto fullWidthToolbarKey = "experimental/fullWidthToolbar";
constexpr auto floatingSidebarsKey = "experimental/floatingSidebars";
constexpr auto sidebarBlurKey = "experimental/sidebarBlur";
constexpr auto sidebarBlurRadiusKey = "experimental/sidebarBlurRadius";
// MultiEffect blurs up to 64 px.
constexpr int defaultSidebarBlurRadiusValue = 48;
constexpr int minimumSidebarBlurRadiusValue = 4;
constexpr int maximumSidebarBlurRadiusValue = 64;
constexpr auto sidebarOpacityKey = "experimental/sidebarOpacity";
constexpr qreal defaultSidebarOpacityValue = 0.72;
constexpr auto sidebarBorderOpacityKey = "appearance/sidebarBorderOpacity";
constexpr qreal defaultSidebarBorderOpacityValue = 0.14;
constexpr auto spaceSwitcherInSidebarKey = "experimental/spaceSwitcherInSidebar";
constexpr auto canvasNameLabelsKey = "experimental/canvasNameLabels";

QString urlToLocalPath(const QUrl &url)
{
    if (url.isLocalFile())
        return url.toLocalFile();
    const QString raw = url.toString().trimmed();
    if (raw.isEmpty())
        return {};
    if (raw.startsWith(QStringLiteral("file:"), Qt::CaseInsensitive))
        return QUrl(raw).toLocalFile();
    return raw;
}

QVariantMap validateSubfolderPath(const QString &rawPath)
{
    QString normalizedInput = rawPath;
    normalizedInput.replace(QLatin1Char('\\'), QLatin1Char('/'));
    const QStringList rawParts = normalizedInput.split(QLatin1Char('/'));

    QStringList segments;
    for (const QString &rawPart : rawParts) {
        const QString part = rawPart.trimmed();
        if (part.isEmpty() || part == QStringLiteral("."))
            continue;
        if (part == QStringLiteral("..")) {
            return {
                { QStringLiteral("ok"), false },
                { QStringLiteral("error"), QObject::tr("Folder path cannot contain \"..\".") },
            };
        }
        if (part.endsWith(QLatin1Char('.'))) {
            return {
                { QStringLiteral("ok"), false },
                { QStringLiteral("error"), QObject::tr("Folder names cannot end with a period.") },
            };
        }
        for (const QChar ch : part) {
            const ushort code = ch.unicode();
            if (code < 0x20 || code == 0x7f
                || ch == QLatin1Char(':') || ch == QLatin1Char('*') || ch == QLatin1Char('?')
                || ch == QLatin1Char('"') || ch == QLatin1Char('<') || ch == QLatin1Char('>')
                || ch == QLatin1Char('|')) {
                return {
                    { QStringLiteral("ok"), false },
                    { QStringLiteral("error"), QObject::tr("Folder name contains unsupported characters.") },
                };
            }
        }
        segments.append(part);
    }

    if (segments.isEmpty()) {
        return {
            { QStringLiteral("ok"), true },
            { QStringLiteral("normalized"), QString::fromLatin1(defaultMediaFolderPathValue) },
            { QStringLiteral("usedDefault"), true },
        };
    }

    if (segments.first().compare(QStringLiteral(".happynotes"), Qt::CaseInsensitive) == 0) {
        return {
            { QStringLiteral("ok"), false },
            { QStringLiteral("error"), QObject::tr("The .happynotes folder is reserved by HappyNotes.") },
        };
    }

    return {
        { QStringLiteral("ok"), true },
        { QStringLiteral("normalized"), segments.join(QLatin1Char('/')) },
        { QStringLiteral("usedDefault"), false },
    };
}

QString storedMediaFolderPath(const QSettings &settings)
{
    const QString raw = settings.value(mediaFolderPathKey, QString::fromLatin1(defaultMediaFolderPathValue)).toString();
    const QVariantMap result = validateSubfolderPath(raw);
    if (result.value(QStringLiteral("ok")).toBool())
        return result.value(QStringLiteral("normalized")).toString();
    return QString::fromLatin1(defaultMediaFolderPathValue);
}

} // namespace

void registerGeneralSettingsQmlType()
{
    qmlRegisterSingletonType<GeneralSettings>("Notes.Editor", 1, 0, "GeneralSettings",
        [](QQmlEngine *, QJSEngine *) -> QObject * { return new GeneralSettings; });
}

GeneralSettings::GeneralSettings(QObject *parent)
    : QObject(parent),
      settings_(QStringLiteral("HAPPYDIAMOND"), QStringLiteral("HappyNotes")),
      autoSave_(settings_.value(autoSaveKey, true).toBool()),
      mediaFolderMode_(static_cast<MediaFolderMode>(qBound(
          int(SpaceSubfolder),
          settings_.value(mediaFolderModeKey, int(SpaceSubfolder)).toInt(),
          int(CurrentFileSubfolder)))),
      mediaFolderPath_(storedMediaFolderPath(settings_)),
      fullWidthToolbar_(settings_.value(fullWidthToolbarKey, false).toBool()),
      floatingSidebars_(settings_.value(floatingSidebarsKey, false).toBool()),
      sidebarBlur_(settings_.value(sidebarBlurKey, true).toBool()),
      sidebarBlurRadius_(qBound(minimumSidebarBlurRadiusValue,
          settings_.value(sidebarBlurRadiusKey, defaultSidebarBlurRadiusValue).toInt(),
          maximumSidebarBlurRadiusValue)),
      sidebarOpacity_(qBound(0.0, settings_.value(sidebarOpacityKey, defaultSidebarOpacityValue).toDouble(), 1.0)),
      sidebarBorderOpacity_(qBound(0.0,
          settings_.value(sidebarBorderOpacityKey, defaultSidebarBorderOpacityValue).toDouble(), 1.0)),
      spaceSwitcherInSidebar_(settings_.value(spaceSwitcherInSidebarKey, false).toBool()),
      canvasNameLabels_(settings_.value(canvasNameLabelsKey, false).toBool())
{
}

void GeneralSettings::setAutoSave(bool enabled)
{
    if (autoSave_ == enabled)
        return;
    autoSave_ = enabled;
    settings_.setValue(autoSaveKey, enabled);
    emit autoSaveChanged();
}

void GeneralSettings::setMediaFolderMode(MediaFolderMode mode)
{
    mode = static_cast<MediaFolderMode>(qBound(int(SpaceSubfolder), int(mode), int(CurrentFileSubfolder)));
    if (mediaFolderMode_ == mode)
        return;
    mediaFolderMode_ = mode;
    settings_.setValue(mediaFolderModeKey, int(mediaFolderMode_));
    emit mediaFolderModeChanged();
}

void GeneralSettings::setMediaFolderPath(const QString &path)
{
    const QVariantMap validation = validateSubfolderPath(path);
    if (!validation.value(QStringLiteral("ok")).toBool())
        return;
    const QString normalized = validation.value(QStringLiteral("normalized")).toString();
    if (mediaFolderPath_ == normalized)
        return;
    mediaFolderPath_ = normalized;
    settings_.setValue(mediaFolderPathKey, mediaFolderPath_);
    emit mediaFolderPathChanged();
}

QString GeneralSettings::defaultMediaFolderPath() const
{
    return QString::fromLatin1(defaultMediaFolderPathValue);
}

QVariantMap GeneralSettings::validateMediaFolderPath(const QString &rawPath) const
{
    return validateSubfolderPath(rawPath);
}

QVariantMap GeneralSettings::resolveChosenMediaFolder(const QUrl &workspaceUrl, const QUrl &chosenFolderUrl) const
{
    const QString workspacePath = urlToLocalPath(workspaceUrl);
    const QString chosenPath = urlToLocalPath(chosenFolderUrl);
    if (workspacePath.isEmpty() || chosenPath.isEmpty()) {
        return {
            { QStringLiteral("ok"), false },
            { QStringLiteral("error"), tr("Could not read the chosen folder.") },
        };
    }

    const QFileInfo workspaceInfo(workspacePath);
    const QFileInfo chosenInfo(chosenPath);
    if (!workspaceInfo.isDir() || !chosenInfo.isDir()) {
        return {
            { QStringLiteral("ok"), false },
            { QStringLiteral("error"), tr("Choose an existing folder inside the current Space.") },
        };
    }

    const QString canonicalWorkspace = workspaceInfo.canonicalFilePath();
    const QString canonicalChosen = chosenInfo.canonicalFilePath();
    if (canonicalWorkspace.isEmpty() || canonicalChosen.isEmpty()) {
        return {
            { QStringLiteral("ok"), false },
            { QStringLiteral("error"), tr("Could not resolve the chosen folder.") },
        };
    }

    const QString rel = QDir(canonicalWorkspace).relativeFilePath(canonicalChosen);
    if (rel.isEmpty() || rel == QStringLiteral(".")) {
        return {
            { QStringLiteral("ok"), true },
            { QStringLiteral("isSpaceRoot"), true },
            { QStringLiteral("relativePath"), QString() },
        };
    }

    if (rel == QStringLiteral("..")
        || rel.startsWith(QStringLiteral("../"))
        || rel.startsWith(QStringLiteral("..\\"))
        || QDir::isAbsolutePath(rel)) {
        return {
            { QStringLiteral("ok"), false },
            { QStringLiteral("error"), tr("Choose a folder inside the current Space.") },
        };
    }

    const QVariantMap validated = validateSubfolderPath(rel);
    if (!validated.value(QStringLiteral("ok")).toBool())
        return validated;

    return {
        { QStringLiteral("ok"), true },
        { QStringLiteral("isSpaceRoot"), false },
        { QStringLiteral("relativePath"), validated.value(QStringLiteral("normalized")).toString() },
    };
}

void GeneralSettings::setFullWidthToolbar(bool enabled)
{
    if (fullWidthToolbar_ == enabled)
        return;
    fullWidthToolbar_ = enabled;
    settings_.setValue(fullWidthToolbarKey, enabled);
    emit fullWidthToolbarChanged();
}

void GeneralSettings::setFloatingSidebars(bool enabled)
{
    if (floatingSidebars_ == enabled)
        return;
    floatingSidebars_ = enabled;
    settings_.setValue(floatingSidebarsKey, enabled);
    emit floatingSidebarsChanged();
}

void GeneralSettings::setSidebarBlur(bool enabled)
{
    if (sidebarBlur_ == enabled)
        return;
    sidebarBlur_ = enabled;
    settings_.setValue(sidebarBlurKey, enabled);
    emit sidebarBlurChanged();
}

void GeneralSettings::setSidebarBlurRadius(int radius)
{
    radius = qBound(minimumSidebarBlurRadiusValue, radius, maximumSidebarBlurRadiusValue);
    if (sidebarBlurRadius_ == radius)
        return;
    sidebarBlurRadius_ = radius;
    settings_.setValue(sidebarBlurRadiusKey, radius);
    emit sidebarBlurRadiusChanged();
}

int GeneralSettings::defaultSidebarBlurRadius() const { return defaultSidebarBlurRadiusValue; }
int GeneralSettings::minimumSidebarBlurRadius() const { return minimumSidebarBlurRadiusValue; }
int GeneralSettings::maximumSidebarBlurRadius() const { return maximumSidebarBlurRadiusValue; }

void GeneralSettings::setSidebarOpacity(qreal opacity)
{
    opacity = qBound(0.0, opacity, 1.0);
    if (qFuzzyCompare(sidebarOpacity_, opacity))
        return;
    sidebarOpacity_ = opacity;
    settings_.setValue(sidebarOpacityKey, opacity);
    emit sidebarOpacityChanged();
}

qreal GeneralSettings::defaultSidebarOpacity() const { return defaultSidebarOpacityValue; }

void GeneralSettings::setSidebarBorderOpacity(qreal opacity)
{
    opacity = qBound(0.0, opacity, 1.0);
    if (qFuzzyCompare(sidebarBorderOpacity_, opacity))
        return;
    sidebarBorderOpacity_ = opacity;
    settings_.setValue(sidebarBorderOpacityKey, opacity);
    emit sidebarBorderOpacityChanged();
}

qreal GeneralSettings::defaultSidebarBorderOpacity() const { return defaultSidebarBorderOpacityValue; }

void GeneralSettings::setSpaceSwitcherInSidebar(bool enabled)
{
    if (spaceSwitcherInSidebar_ == enabled)
        return;
    spaceSwitcherInSidebar_ = enabled;
    settings_.setValue(spaceSwitcherInSidebarKey, enabled);
    emit spaceSwitcherInSidebarChanged();
}

void GeneralSettings::setCanvasNameLabels(bool enabled)
{
    if (canvasNameLabels_ == enabled)
        return;
    canvasNameLabels_ = enabled;
    settings_.setValue(canvasNameLabelsKey, enabled);
    emit canvasNameLabelsChanged();
}
