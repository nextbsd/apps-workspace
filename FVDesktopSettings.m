/*
 * This file is part of Workspace.
 * Copyright (C) 2026 FileViewer contributors
 *
 * Workspace is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License version 3,
 * as published by the Free Software Foundation.
 *
 * Workspace is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with Workspace. If not, see <https://www.gnu.org/licenses/>.
 *
 * SPDX-License-Identifier: GPL-3.0-only
 */

#import "FVDesktopSettings.h"
#import <GNUstepGUI/GSTheme.h>
#import "FVMetrics.h"

/* libs-gui's current display server (GSDisplayServer.h, whose header
   doesn't build cleanly with -Wextra). */
@class GSDisplayServer;
APPKIT_EXPORT GSDisplayServer *GSCurrentServer (void);

NSString *const FVDesktopSettingsChangedNotification = @"org.nextbsd.DesktopSettingsChanged";

static NSString *const FVMinimizeStyleKey = @"NBMinimizeStyle";
static NSString *const FVDockPositionKey = @"NBDockPosition";
static NSString *const FVMenuStyleKey = @"NBMenuStyle";
static NSString *const FVWindowModeKey = @"NBWindowMode";
static NSString *const FVDockStyleKey = @"NBDockStyle";
/* NBScrollerStyle: which side scrollers are on and where their arrows
   go. GNUstep reads its own two keys, NSScrollViewInterfaceStyle (the
   side) and GSScrollerArrowsSameEnd (the arrows); Workspace writes them
   in NSGlobalDomain from this one. */
static NSString *const FVScrollerStyleKey = @"NBScrollerStyle";
/* NBAppearance (dark or light) and NBWindowStyle (the title bar buttons:
   NeXT, Mac traffic lights, or Windows' minimize, maximize and close at
   the right, saved as "tiling") are the theme's to draw; it redraws every app at once when
   told of a change. */
static NSString *const FVAppearanceKey = @"NBAppearance";
static NSString *const FVWindowStyleKey = @"NBWindowStyle";
/* NBDesktopIcons: what the desktop shows. "files", what's in ~/Desktop;
   "disks", the startup disk and the connected disks as well. Not the
   theme's: the style decides by default (Mac shows the disks, as a Mac
   does; NeXT and Windows, only the files, as Windows 11 does). The older
   "show" and "hide" read as "disks" and "files". */
static NSString *const FVDesktopIconsKey = @"NBDesktopIcons";

/* The per-mode dictionaries, { stacking = {...}; }: the user's in
   NSGlobalDomain, the theme's in its Info.plist. Windows always stack
   now: Preferences no longer offers tiling, whose windows hid the
   desktop icons, and a saved tiling mode goes back to stacking at login
   (+syncWindowServer). Its old { tiling = {...}; } entry is left alone. */
static NSString *const FVModeSettingsKey = @"NBModeSettings";
static NSString *const FVModeDefaultsKey = @"NBModeDefaults";

/* WindowServer's settings: its defaults domain, its window mode (kept at
   stacking) and its focus rule. */
static NSString *const FVWindowServerDomain = @"org.nextbsd.WindowServer";
static NSString *const FVWSWindowModeKey = @"WindowMode";
static NSString *const FVWSFocusFollowsMouseKey = @"TilingFocusFollowsMouse";

/* The Dock keeps its own placement, DockPlacement in its defaults domain,
   as its DockPlacement enumeration: left top, left centre, right top,
   right centre, top, bottom. Its domain is Dock; it was DockWM before
   the Dock was renamed (nextbsd/apps-dock#36). */
static NSString *const FVDockDomain = @"Dock";
static NSString *const FVOldDockDomain = @"DockWM";
static NSString *const FVDockPlacementKey = @"DockPlacement";
enum
{
  FVDockLeftTop = 0,
  FVDockLeftCenter,
  FVDockRightTop,
  FVDockRightCenter,
  FVDockTop,
  FVDockBottom
};

/* The pop-up tags. */
enum
{
  FVTagMinimize = 1,
  FVTagDock,
  FVTagMenu,
  FVTagDockStyle,
  FVTagScrollerStyle,
  FVTagAppearance,
  FVTagWindowStyle,
  FVTagDesktopIcons
};

/* The settings shown here: their values (in menu order), the titles for
   them, and the built-in default. */
static NSArray *
FVAllowedValues (NSString *key)
{
  if ([key isEqual:FVMinimizeStyleKey])
    return [NSArray arrayWithObjects:@"nextstep", @"previews", @"dock", nil];
  if ([key isEqual:FVDockPositionKey])
    return [NSArray arrayWithObjects:@"right", @"left", @"top", @"bottom", nil];
  if ([key isEqual:FVMenuStyleKey])
    return [NSArray arrayWithObjects:@"nextstep", @"macmenubar", @"inwindow", nil];
  if ([key isEqual:FVDockStyleKey])
    return [NSArray arrayWithObjects:@"nextstep", @"classic", @"mac", @"tiling", nil];
  if ([key isEqual:FVScrollerStyleKey])
    return [NSArray arrayWithObjects:@"nextstep", @"mac", @"split", nil];
  if ([key isEqual:FVAppearanceKey])
    return [NSArray arrayWithObjects:@"dark", @"light", nil];
  if ([key isEqual:FVWindowStyleKey])
    return [NSArray arrayWithObjects:@"nextstep", @"mac", @"tiling", nil];
  if ([key isEqual:FVDesktopIconsKey])
    return [NSArray arrayWithObjects:@"files", @"disks", nil];
  return nil;
}

static NSArray *
FVValueTitles (NSString *key)
{
  if ([key isEqual:FVMinimizeStyleKey])
    return [NSArray arrayWithObjects:NSLocalizedString(@"NeXT miniwindows", nil), NSLocalizedString(@"WindowServer previews", nil),
                                     NSLocalizedString(@"Into the Dock", nil), nil];
  if ([key isEqual:FVDockPositionKey])
    return [NSArray arrayWithObjects:NSLocalizedString(@"Right", nil), NSLocalizedString(@"Left", nil), NSLocalizedString(@"Top", nil), NSLocalizedString(@"Bottom", nil), nil];
  if ([key isEqual:FVMenuStyleKey])
    return [NSArray arrayWithObjects:@"NeXT", NSLocalizedString(@"Mac (menu bar)", nil),
                                     NSLocalizedString(@"Windows (in each window)", nil), nil];
  if ([key isEqual:FVDockStyleKey])
    return [NSArray arrayWithObjects:@"NeXT", NSLocalizedString(@"Original NeXT", nil), NSLocalizedString(@"Mac", nil), NSLocalizedString(@"Windows", nil), nil];
  if ([key isEqual:FVScrollerStyleKey])
    return [NSArray arrayWithObjects:@"NeXT", NSLocalizedString(@"Mac", nil), NSLocalizedString(@"Windows", nil), nil];
  if ([key isEqual:FVAppearanceKey])
    return [NSArray arrayWithObjects:NSLocalizedString(@"Dark", nil), NSLocalizedString(@"Light", nil), nil];
  if ([key isEqual:FVWindowStyleKey])
    return [NSArray arrayWithObjects:@"NeXT", NSLocalizedString(@"Mac", nil), NSLocalizedString(@"Windows", nil), nil];
  if ([key isEqual:FVDesktopIconsKey])
    return [NSArray arrayWithObjects:NSLocalizedString(@"Files and folders", nil), NSLocalizedString(@"Files, folders and disks", nil), nil];
  return nil;
}

static NSString *
FVBuiltinValue (NSString *key)
{
  if ([key isEqual:FVMinimizeStyleKey])
    return @"dock";
  if ([key isEqual:FVDockPositionKey])
    return @"right";
  if ([key isEqual:FVMenuStyleKey])
    return @"nextstep";
  if ([key isEqual:FVDockStyleKey])
    return @"nextstep";
  if ([key isEqual:FVScrollerStyleKey])
    return @"nextstep";
  if ([key isEqual:FVAppearanceKey])
    return @"dark";
  if ([key isEqual:FVWindowStyleKey])
    return @"nextstep";
  return nil;
}

static BOOL
FVIsPerMode (NSString *key)
{
  return [key isEqual:FVDockPositionKey] || [key isEqual:FVMenuStyleKey];
}

static NSString *
FVValidValue (id value, NSString *key)
{
  /* Desktop icons' values from before files and disks: Show put the
     disks on the desktop too; Hide put nothing, and now the files are
     always there. */
  if ([key isEqual:FVDesktopIconsKey] && [value isEqual:@"show"])
    return @"disks";
  if ([key isEqual:FVDesktopIconsKey] && [value isEqual:@"hide"])
    return @"files";
  if ([value isKindOfClass:[NSString class]] && [FVAllowedValues (key) containsObject:value])
    return value;
  return nil;
}

/* modes[mode][key], when both are dictionaries. */
static id
FVModeValue (id modes, NSString *mode, NSString *key)
{
  if (![modes isKindOfClass:[NSDictionary class]])
    return nil;
  id entry = [modes objectForKey:mode];
  return [entry isKindOfClass:[NSDictionary class]] ? [entry objectForKey:key] : nil;
}

static NSString *
FVTitleForValue (NSString *key, NSString *value)
{
  NSUInteger i = [FVAllowedValues (key) indexOfObject:value];
  return i == NSNotFound ? value : [FVValueTitles (key) objectAtIndex:i];
}

/* A style card. The chosen one is ringed in the accent colour: the
   theme's pushed-in look for a button that is on is too faint in Dark to
   pick out a card by. */
@interface FVPresetButton : NSButton
@end

@implementation FVPresetButton
- (void)drawRect:(NSRect)rect
{
  [super drawRect:rect];
  if ([self state] == NSOnState)
    {
      NSBezierPath *ring = [NSBezierPath bezierPath];
      [ring appendBezierPathWithRoundedRect:NSInsetRect ([self bounds], 2, 2)
                                    xRadius:6
                                    yRadius:6];
      [ring setLineWidth:2];
      [[NSColor keyboardFocusIndicatorColor] set];
      [ring stroke];
    }
}
@end

@implementation FVDesktopSettings

/*
 * The lookup in nextbsd-theme's NBDesktopSettings.h; keep them in step.
 * The theme's default for a mode: NBModeDefaults[mode] (Dock position and
 * menu style only), then the plain key, then the built-in value.
 */
+ (NSString *)themeDefaultForKey:(NSString *)key mode:(NSString *)mode
{
  if ([key isEqual:FVDesktopIconsKey])
    return [[self effectiveValueForKey:FVWindowStyleKey mode:mode] isEqual:@"mac"]
               ? @"disks" : @"files";
  NSDictionary *info = [[GSTheme theme] infoDictionary];
  NSString *value = nil;
  if (FVIsPerMode (key))
    value = FVValidValue (FVModeValue ([info objectForKey:FVModeDefaultsKey], mode, key), key);
  if (value == nil)
    value = FVValidValue ([info objectForKey:key], key);
  return value ? value : FVBuiltinValue (key);
}

/* The user's choice for a mode, as saved (NSGlobalDomain), or nil. In
   stacking, a plain key from before the settings were kept per mode
   counts. */
+ (NSString *)userValueForKey:(NSString *)key mode:(NSString *)mode
{
  NSDictionary *global = [[NSUserDefaults standardUserDefaults]
      persistentDomainForName:NSGlobalDomain];
  if (!FVIsPerMode (key))
    return FVValidValue ([global objectForKey:key], key);
  NSString *value = FVValidValue (FVModeValue ([global objectForKey:FVModeSettingsKey], mode, key),
                                  key);
  if (value == nil && [mode isEqual:@"stacking"])
    value = FVValidValue ([global objectForKey:key], key);
  return value;
}

+ (NSString *)windowMode
{
  return @"stacking";
}

/* The setting as saved: the user's, else the theme's. */
+ (NSString *)savedValueForKey:(NSString *)key mode:(NSString *)mode
{
  NSString *value;
  if (FVIsPerMode (key))
    value = [self userValueForKey:key mode:mode];
  else
    value = FVValidValue ([[NSUserDefaults standardUserDefaults] objectForKey:key], key);
  return value ? value : [self themeDefaultForKey:key mode:mode];
}

/* As on macOS, the Dock is never at the top with the Mac menu bar, above
   or below it; the NeXT and in-window menu styles keep the top. */
+ (BOOL)dockCanBeAtTopInMode:(NSString *)mode
{
  return ![[self savedValueForKey:FVMenuStyleKey mode:mode] isEqual:@"macmenubar"];
}

/* A Dock position as it is used in a mode: a top Dock goes to the bottom,
   macOS's default, while the Dock can't be at the top. The saved one stays
   top, for the NeXT style. */
+ (NSString *)dockPosition:(NSString *)position inMode:(NSString *)mode
{
  if ([position isEqual:@"top"] && ![self dockCanBeAtTopInMode:mode])
    return @"bottom";
  return position;
}

+ (NSString *)effectiveValueForKey:(NSString *)key mode:(NSString *)mode
{
  NSString *value = [self savedValueForKey:key mode:mode];
  if ([key isEqual:FVDockPositionKey])
    value = [self dockPosition:value inMode:mode];
  return value;
}

+ (NSString *)themeDefaultForKey:(NSString *)key
{
  return [self themeDefaultForKey:key mode:[self windowMode]];
}

+ (NSString *)userValueForKey:(NSString *)key
{
  return [self userValueForKey:key mode:[self windowMode]];
}

+ (NSString *)effectiveValueForKey:(NSString *)key
{
  if ([key isEqual:FVWindowModeKey])
    return [self windowMode];
  return [self effectiveValueForKey:key mode:[self windowMode]];
}

+ (BOOL)returnRenames
{
  return [[self effectiveValueForKey:FVWindowStyleKey] isEqual:@"mac"];
}

+ (BOOL)desktopShowsDisks
{
  return [[self effectiveValueForKey:FVDesktopIconsKey] isEqual:@"disks"];
}

/* ---- WindowServer ---- */

+ (NSDictionary *)windowServerDefaults
{
  return [[NSUserDefaults standardUserDefaults] persistentDomainForName:FVWindowServerDomain];
}

/* WindowServer's window mode as saved, else its built-in stacking. */
+ (NSString *)windowServerValueForKey:(NSString *)key
{
  id value = [[self windowServerDefaults] objectForKey:key];
  if ([value isKindOfClass:[NSString class]] || [value isKindOfClass:[NSNumber class]])
    return [value description];
  return @"stacking";
}

/*
 * Keep WindowServer settings in the user's org.nextbsd.WindowServer
 * defaults (the next login sends them) and send them to WindowServer now,
 * through the NextBSD backend (-[NextBSDServer setWindowServerSettings:]).
 * Other backends (X11) only keep them.
 */
+ (void)setWindowServerSettings:(NSDictionary *)settings
{
  NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
  NSMutableDictionary *domain = AUTORELEASE ([[self windowServerDefaults] mutableCopy]);
  if (domain == nil)
    domain = [NSMutableDictionary dictionary];
  [domain addEntriesFromDictionary:settings];
  [defaults setPersistentDomain:domain forName:FVWindowServerDomain];
  [defaults synchronize];

  id server = (id)GSCurrentServer ();
  SEL sel = @selector (setWindowServerSettings:);
  if ([server respondsToSelector:sel])
    [server performSelector:sel withObject:settings];
}

/* GNUstep's scroller keys for the scroller style in effect, written when
   they differ: at login (the theme's default may have changed) and when
   the setting changes. Apps opened afterwards lay out their scrollers so. */
+ (void)syncScrollerStyle
{
  NSString *style = [self effectiveValueForKey:FVScrollerStyleKey];
  NSString *side = [style isEqual:@"nextstep"] ? @"NSNextStepInterfaceStyle"
                                               : @"NSMacintoshInterfaceStyle";
  NSNumber *sameEnd = [NSNumber numberWithBool:![style isEqual:@"split"]];
  NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
  NSMutableDictionary *global = AUTORELEASE ([[defaults persistentDomainForName:NSGlobalDomain]
      mutableCopy]);
  if (global == nil)
    global = [NSMutableDictionary dictionary];
  if ([side isEqual:[global objectForKey:@"NSScrollViewInterfaceStyle"]]
      && [sameEnd isEqual:[global objectForKey:@"GSScrollerArrowsSameEnd"]])
    return;
  [global setObject:side forKey:@"NSScrollViewInterfaceStyle"];
  [global setObject:sameEnd forKey:@"GSScrollerArrowsSameEnd"];
  [defaults setPersistentDomain:global forName:NSGlobalDomain];
  [defaults synchronize];
}

+ (void)syncWindowServer
{
  NSString *mode = [self windowMode];
  NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
  NSMutableDictionary *global = AUTORELEASE ([[defaults persistentDomainForName:NSGlobalDomain]
      mutableCopy]);

  /* A tiling mode saved before Preferences dropped it: back to stacking,
     for the Dock and the theme, which read NBWindowMode themselves. */
  if (global != nil && [global objectForKey:FVWindowModeKey] != nil
      && ![[global objectForKey:FVWindowModeKey] isEqual:mode])
    {
      [global setObject:mode forKey:FVWindowModeKey];
      [defaults setPersistentDomain:global forName:NSGlobalDomain];
      [defaults synchronize];
      [[NSDistributedNotificationCenter defaultCenter]
          postNotificationName:FVDesktopSettingsChangedNotification
                        object:nil
                      userInfo:[NSDictionary dictionaryWithObjectsAndKeys:
                                   FVWindowModeKey, @"key", mode, @"value", nil]
                 deliverImmediately:YES];
    }
  if (![[self windowServerValueForKey:FVWSWindowModeKey] isEqual:mode])
    [self setWindowServerSettings:[NSDictionary dictionaryWithObject:mode
                                                              forKey:FVWSWindowModeKey]];
  [self syncFocusFollowsMouse];
}

/* With the Mac menu bar, the focus (and with it the menu bar) moves only
   on a click or when an app opens, as on a Mac. WindowServer's key for
   it still has its tiling name. */
+ (void)syncFocusFollowsMouse
{
  NSString *follows = [[self effectiveValueForKey:FVMenuStyleKey] isEqual:@"macmenubar"]
                        ? @"false" : @"true";
  if (![[[self windowServerDefaults] objectForKey:FVWSFocusFollowsMouseKey]
          isEqual:follows])
    [self setWindowServerSettings:[NSDictionary dictionaryWithObject:follows
                                                              forKey:FVWSFocusFollowsMouseKey]];
}

/* ---- the tab ---- */

/* A small picture of a style's desktop, 120x72: NeXT (a floating menu at
   the top left, the Dock down the right as tiles), Mac (a menu bar, a
   see-through Dock along the bottom) or Windows (menus inside the
   windows, the taskbar along the bottom). */
static NSImage *
FVPresetImage (NSUInteger preset)
{
  NSSize size = NSMakeSize (120, 72);
  NSImage *image = AUTORELEASE ([[NSImage alloc] initWithSize:size]);
  NSColor *desk = [NSColor colorWithCalibratedRed:0.10 green:0.22 blue:0.30 alpha:1];
  NSColor *bar = [NSColor colorWithCalibratedWhite:0.10 alpha:1];
  NSColor *window = [NSColor colorWithCalibratedWhite:0.82 alpha:1];
  NSColor *title = [NSColor colorWithCalibratedWhite:0.35 alpha:1];
  NSColor *icon = [NSColor colorWithCalibratedRed:0.30 green:0.70 blue:0.95 alpha:1];
  NSUInteger i;

  [image lockFocus];
  [desk set];
  NSRectFill (NSMakeRect (0, 0, size.width, size.height));
  if (preset == 0)
    {
      [window set];
      NSRectFill (NSMakeRect (30, 14, 56, 40));
      [title set];
      NSRectFill (NSMakeRect (30, 50, 56, 4));
      [bar set];
      NSRectFill (NSMakeRect (4, 46, 18, 22));
      for (i = 0; i < 4; i++)
        {
          [[NSColor colorWithCalibratedWhite:0.30 alpha:1] set];
          NSRectFill (NSMakeRect (102, 56 - i * 16, 14, 14));
          [icon set];
          NSRectFill (NSMakeRect (105, 59 - i * 16, 8, 8));
        }
    }
  else if (preset == 1)
    {
      [[bar colorWithAlphaComponent:0.8] set];
      NSRectFill (NSMakeRect (0, 66, size.width, 6));
      [window set];
      NSRectFill (NSMakeRect (24, 20, 64, 38));
      [title set];
      NSRectFill (NSMakeRect (24, 54, 64, 4));
      [[NSColor colorWithCalibratedWhite:0.12 alpha:0.55] set];
      [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect (34, 2, 52, 13)
                                       xRadius:4 yRadius:4] fill];
      [icon set];
      for (i = 0; i < 4; i++)
        NSRectFill (NSMakeRect (38 + i * 12, 5, 8, 8));
    }
  else
    {
      /* Windows: windows with their menus inside, buttons at the right,
         and the taskbar across the bottom, its icons in the middle. */
      [window set];
      NSRectFill (NSMakeRect (14, 26, 60, 40));
      NSRectFill (NSMakeRect (46, 20, 62, 36));
      [title set];
      NSRectFill (NSMakeRect (14, 62, 60, 4));
      NSRectFill (NSMakeRect (46, 52, 62, 4));
      [[NSColor colorWithCalibratedWhite:0.62 alpha:1] set];
      NSRectFill (NSMakeRect (46, 48, 62, 3));
      [bar set];
      NSRectFill (NSMakeRect (0, 0, size.width, 13));
      [icon set];
      for (i = 0; i < 4; i++)
        NSRectFill (NSMakeRect (38 + i * 12, 3, 8, 8));
      [[NSColor colorWithCalibratedWhite:0.75 alpha:1] set];
      NSRectFill (NSMakeRect (104, 5, 12, 3));
    }
  [image unlockFocus];
  return image;
}

static NSTextField *
FVLabel (NSRect frame, NSString *text)
{
  NSTextField *label = AUTORELEASE ([[NSTextField alloc] initWithFrame:frame]);
  [label setStringValue:text];
  [label setEditable:NO];
  [label setSelectable:NO];
  [label setBordered:NO];
  [label setBezeled:NO];
  [label setDrawsBackground:NO];
  return label;
}

- (NSPopUpButton *)popUpWithTag:(NSInteger)tag
                          label:(NSString *)title
                            row:(CGFloat)y
                         action:(SEL)action
{
  NSRect frame = [view frame];
  CGFloat labelWidth = 150;
  CGFloat popUpX = FVBoxInset + labelWidth + FVLabelGap;
  NSTextField *label = FVLabel (NSMakeRect (FVBoxInset, y, labelWidth, FVFieldHeight),
                                title);
  [label setAlignment:NSRightTextAlignment];
  [view addSubview:label];

  NSPopUpButton *popUp = [[NSPopUpButton alloc]
      initWithFrame:NSMakeRect (popUpX, y, NSWidth (frame) - popUpX - FVBoxInset,
                                FVFieldHeight)
          pullsDown:NO];
  [popUp setTarget:self];
  [popUp setAction:action];
  [popUp setTag:tag];
  [view addSubview:popUp];
  return popUp;
}

- (NSPopUpButton *)popUpForKey:(NSString *)key label:(NSString *)title row:(CGFloat)y
{
  NSInteger tag = [key isEqual:FVMinimizeStyleKey] ? FVTagMinimize
                  : [key isEqual:FVDockPositionKey] ? FVTagDock
                  : [key isEqual:FVMenuStyleKey]    ? FVTagMenu
                  : [key isEqual:FVDockStyleKey]    ? FVTagDockStyle
                  : [key isEqual:FVScrollerStyleKey] ? FVTagScrollerStyle
                  : [key isEqual:FVAppearanceKey]   ? FVTagAppearance
                  : [key isEqual:FVWindowStyleKey]  ? FVTagWindowStyle
                                                    : FVTagDesktopIcons;
  return [self popUpWithTag:tag label:title row:y action:@selector (choose:)];
}

- (id)initWithFrame:(NSRect)frame
{
  if ((self = [super init]) == nil)
    return nil;
  view = [[NSView alloc] initWithFrame:frame];
  /* y is the bottom of the row being laid out, from the top down. */
  CGFloat y = NSHeight (frame) - FVBoxInset - FVFieldHeight;
  CGFloat step = FVFieldHeight + FVStackGap;

  /* The style presets, each a picture of its desktop: a starting point
     the settings below can change. */
  [view addSubview:FVLabel (NSMakeRect (FVBoxInset, y, 300, FVFieldHeight),
                            NSLocalizedString(@"Choose your style:", nil))];
  presetButtons = [[NSMutableArray alloc] init];
  NSArray *presetNames = [NSArray arrayWithObjects:@"NeXT", NSLocalizedString(@"Mac", nil), NSLocalizedString(@"Windows", nil), nil];
  CGFloat column = (NSWidth (frame) - 2 * FVBoxInset) / 3;
  NSUInteger i;
  for (i = 0; i < 3; i++)
    {
      NSButton *button = [[FVPresetButton alloc]
          initWithFrame:NSMakeRect (FVBoxInset + i * column + (column - 136) / 2,
                                    y - FVLabelGap - 108, 136, 108)];
      [button setButtonType:NSPushOnPushOffButton];
      [button setBordered:YES];
      [button setImage:FVPresetImage (i)];
      [button setImagePosition:NSImageAbove];
      [button setTitle:[presetNames objectAtIndex:i]];
      [button setTag:i];
      [button setTarget:self];
      [button setAction:@selector (choosePreset:)];
      [view addSubview:button];
      [presetButtons addObject:button];
      RELEASE (button);
    }
  y -= FVLabelGap + 108 + FVGroupGap + FVFieldHeight;

  dockPopUp = [self popUpForKey:FVDockPositionKey label:NSLocalizedString(@"Dock position:", nil) row:y];
  y -= step;
  /* NeXT floating menus with tear-off, a menu in every window, or a Mac
     menu bar along the top; running apps switch at once (the NextBSD
     backend, libs-back#3). */
  menuPopUp = [self popUpForKey:FVMenuStyleKey label:NSLocalizedString(@"Menu style:", nil) row:y];
  y -= step;
  minimizePopUp = [self popUpForKey:FVMinimizeStyleKey label:NSLocalizedString(@"Minimize windows:", nil) row:y];
  y -= step;
  /* NBDockStyle, named for the presets: NeXT, a tile behind each icon
     (the theme's common_Tile) and no lines between the Dock's sections
     (the NextBSD theme's default); Original NeXT ("classic"), the same
     with GNUstep's grey tile, as NeXTSTEP's Dock was, which the Light
     appearance chooses; Mac, the lines on a see-through panel, as macOS's
     Dock has; Windows, a taskbar across the bottom as Windows 11's. */
  dockStylePopUp = [self popUpForKey:FVDockStyleKey label:NSLocalizedString(@"Dock style:", nil) row:y];
  y -= step;
  /* NBScrollerStyle: NeXTSTEP's scrollers on the left with both arrows
     at the bottom, or on the right as on a Mac, with the arrows together
     or one at each end. */
  scrollerStylePopUp = [self popUpForKey:FVScrollerStyleKey label:NSLocalizedString(@"Scroller style:", nil) row:y];
  y -= step;
  windowStylePopUp = [self popUpForKey:FVWindowStyleKey label:NSLocalizedString(@"Window style:", nil) row:y];
  y -= step;
  appearancePopUp = [self popUpForKey:FVAppearanceKey label:NSLocalizedString(@"Appearance:", nil) row:y];
  y -= step;
  desktopIconsPopUp = [self popUpForKey:FVDesktopIconsKey label:NSLocalizedString(@"Desktop icons:", nil) row:y];

  [view addSubview:FVLabel (NSMakeRect (FVBoxInset, FVBoxInset,
                                        NSWidth (frame) - 2 * FVBoxInset, 36),
                            NSLocalizedString(@"The theme sets the defaults; changes apply at once.", nil))];

  /* The theme's defaults show in the "Use theme default" items. */
  [[NSNotificationCenter defaultCenter] addObserver:self
                                           selector:@selector (themeDidActivate:)
                                               name:GSThemeDidActivateNotification
                                             object:nil];
  /* The Dock's own Settings changes its position too. */
  [[NSDistributedNotificationCenter defaultCenter]
      addObserver:self
         selector:@selector (desktopSettingsDidChange:)
             name:FVDesktopSettingsChangedNotification
           object:nil];
  [self refresh];
  return self;
}

- (NSView *)view
{
  return view;
}

- (NSString *)keyForPopUp:(NSPopUpButton *)popUp
{
  switch ([popUp tag])
    {
    case FVTagMinimize:
      return FVMinimizeStyleKey;
    case FVTagDock:
      return FVDockPositionKey;
    case FVTagDockStyle:
      return FVDockStyleKey;
    case FVTagScrollerStyle:
      return FVScrollerStyleKey;
    case FVTagAppearance:
      return FVAppearanceKey;
    case FVTagWindowStyle:
      return FVWindowStyleKey;
    case FVTagDesktopIcons:
      return FVDesktopIconsKey;
    default:
      return FVMenuStyleKey;
    }
}

/* "Use theme default (…)" first, then each value; the Dock position and
   menu style for the current window mode. */
- (void)fillPopUp:(NSPopUpButton *)popUp
{
  NSString *key = [self keyForPopUp:popUp];
  NSString *mode = [[self class] windowMode];
  NSArray *values = FVAllowedValues (key);
  NSArray *titles = FVValueTitles (key);
  NSString *user = [[self class] userValueForKey:key mode:mode];
  NSString *theme = [[self class] themeDefaultForKey:key mode:mode];
  BOOL dock = [key isEqual:FVDockPositionKey];
  BOOL noTop = dock && ![[self class] dockCanBeAtTopInMode:mode];
  NSUInteger i;
  NSInteger index;

  /* The Dock position as it is used: with the Mac menu bar, Top isn't
     offered and a saved top shows as the bottom, where the Dock is. */
  if (dock)
    {
      user = user ? [[self class] dockPosition:user inMode:mode] : nil;
      theme = [[self class] dockPosition:theme inMode:mode];
    }
  [popUp removeAllItems];
  [popUp addItemWithTitle:[NSString stringWithFormat:[key isEqual:FVDesktopIconsKey]
                                                          ? NSLocalizedString(@"Use style default (%@)", nil)
                                                          : NSLocalizedString(@"Use theme default (%@)", nil),
      FVTitleForValue (key, theme)]];
  [[popUp lastItem] setRepresentedObject:nil];
  for (i = 0; i < [values count]; i++)
    {
      if (noTop && [[values objectAtIndex:i] isEqual:@"top"])
        continue;
      [popUp addItemWithTitle:[titles objectAtIndex:i]];
      [[popUp lastItem] setRepresentedObject:[values objectAtIndex:i]];
    }
  index = user ? [popUp indexOfItemWithRepresentedObject:user] : -1;
  [popUp selectItemAtIndex:index < 0 ? 0 : index];
  if (dock)
    [popUp setToolTip:noTop ? NSLocalizedString(@"The Dock can't be at the top with the Mac menu bar.", nil) : nil];
}

- (void)selectValue:(NSString *)value inPopUp:(NSPopUpButton *)popUp
{
  NSInteger i = [popUp indexOfItemWithRepresentedObject:value];
  if (i < 0)
    {
      /* A value set elsewhere (wsctl, a plist): show it as it is. */
      [popUp addItemWithTitle:[NSString stringWithFormat:NSLocalizedString(@"%@ pixels", nil), value]];
      [[popUp lastItem] setRepresentedObject:value];
      i = [popUp numberOfItems] - 1;
    }
  [popUp selectItemAtIndex:i];
}

- (void)refresh
{
  [[NSUserDefaults standardUserDefaults] synchronize];
  [self fillPopUp:dockPopUp];
  [self fillPopUp:menuPopUp];
  [self fillPopUp:minimizePopUp];
  [self fillPopUp:dockStylePopUp];
  [self fillPopUp:scrollerStylePopUp];
  [self fillPopUp:windowStylePopUp];
  [self fillPopUp:appearancePopUp];
  [self fillPopUp:desktopIconsPopUp];

  /* The preset the settings match, if any. */
  NSString *menu = [[self class] effectiveValueForKey:FVMenuStyleKey];
  NSString *dockStyle = [[self class] effectiveValueForKey:FVDockStyleKey];
  NSInteger preset = -1;
  /* ("tiling" is the Windows style's saved value, from when it was
     named for tiling.) */
  if ([[[self class] effectiveValueForKey:FVWindowStyleKey] isEqual:@"tiling"]
      && [dockStyle isEqual:@"tiling"] && [menu isEqual:@"inwindow"])
    preset = 2;
  else if ([menu isEqual:@"macmenubar"] && [dockStyle isEqual:@"mac"])
    preset = 1;
  else if ([menu isEqual:@"nextstep"]
           && ([dockStyle isEqual:@"nextstep"] || [dockStyle isEqual:@"classic"]))
    preset = 0;
  NSEnumerator *buttons = [presetButtons objectEnumerator];
  NSButton *button;
  while ((button = [buttons nextObject]) != nil)
    [button setState:[button tag] == preset ? NSOnState : NSOffState];
}

- (void)themeDidActivate:(NSNotification *)note
{
  [self refresh];
}

/* Another app (the Dock's Settings) changed the Dock position or the menu
   style: show it. */
- (void)desktopSettingsDidChange:(NSNotification *)note
{
  id key = [[note userInfo] objectForKey:@"key"];
  if ([key isEqual:FVDockPositionKey] || [key isEqual:FVMenuStyleKey]
      || [key isEqual:FVModeSettingsKey])
    [self refresh];
}

/* Tell the Dock where to go: it reads DockPlacement. Keep its centring
   along the left and right edges. A Dock not yet renamed still reads the
   DockWM domain: that one follows too, where it exists. */
- (void)updateDockPlacement:(NSString *)position
{
  [self updateDockPlacement:position inDomain:FVDockDomain];
  if ([[NSUserDefaults standardUserDefaults] persistentDomainForName:FVOldDockDomain] != nil)
    [self updateDockPlacement:position inDomain:FVOldDockDomain];
}

- (void)updateDockPlacement:(NSString *)position inDomain:(NSString *)name
{
  NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
  NSMutableDictionary *dock = AUTORELEASE ([[defaults persistentDomainForName:name]
      mutableCopy]);
  if (dock == nil)
    dock = [NSMutableDictionary dictionary];
  id old = [dock objectForKey:FVDockPlacementKey];
  BOOL centred = [old respondsToSelector:@selector (integerValue)]
      && ([old integerValue] == FVDockLeftCenter || [old integerValue] == FVDockRightCenter);
  NSInteger placement;
  if ([position isEqual:@"left"])
    placement = centred ? FVDockLeftCenter : FVDockLeftTop;
  else if ([position isEqual:@"top"])
    placement = FVDockTop;
  else if ([position isEqual:@"bottom"])
    placement = FVDockBottom;
  else
    placement = centred ? FVDockRightCenter : FVDockRightTop;
  [dock setObject:[NSNumber numberWithInteger:placement] forKey:FVDockPlacementKey];
  [defaults setPersistentDomain:dock forName:name];
}

- (void)postChangeOfKey:(NSString *)key value:(NSString *)value
{
  NS_DURING
    {
      [[NSDistributedNotificationCenter defaultCenter]
          postNotificationName:FVDesktopSettingsChangedNotification
                        object:nil
                      userInfo:[NSDictionary dictionaryWithObjectsAndKeys:key, @"key", value,
                                                                          @"value", nil]
            deliverImmediately:YES];
    }
  NS_HANDLER
    {
      NSLog (@"Workspace: can't post %@: %@", FVDesktopSettingsChangedNotification,
             [localException reason]);
    }
  NS_ENDHANDLER
}

/*
 * Save the user's choice for the Dock position or menu style in the
 * current mode's NBModeSettings entry (nil: use the theme's). A plain key
 * from before settings were kept per mode was the stacking choice: it
 * moves there first.
 */
- (void)setModeValue:(NSString *)value forKey:(NSString *)key inDomain:(NSMutableDictionary *)global
{
  NSMutableDictionary *modes = [NSMutableDictionary dictionary];
  id saved = [global objectForKey:FVModeSettingsKey];
  if ([saved isKindOfClass:[NSDictionary class]])
    {
      NSEnumerator *e = [saved keyEnumerator];
      id mode;
      while ((mode = [e nextObject]) != nil)
        if ([[saved objectForKey:mode] isKindOfClass:[NSDictionary class]])
          [modes setObject:AUTORELEASE ([[saved objectForKey:mode] mutableCopy]) forKey:mode];
    }
  NSMutableDictionary *stacking = [modes objectForKey:@"stacking"];
  NSString *legacy = FVValidValue ([global objectForKey:key], key);
  if (legacy != nil)
    {
      if (stacking == nil)
        [modes setObject:(stacking = [NSMutableDictionary dictionary]) forKey:@"stacking"];
      if ([stacking objectForKey:key] == nil)
        [stacking setObject:legacy forKey:key];
    }
  [global removeObjectForKey:key];

  NSString *mode = [[self class] windowMode];
  NSMutableDictionary *entry = [modes objectForKey:mode];
  if (entry == nil)
    [modes setObject:(entry = [NSMutableDictionary dictionary]) forKey:mode];
  if (value)
    [entry setObject:value forKey:key];
  else
    [entry removeObjectForKey:key];
  if ([entry count] == 0)
    [modes removeObjectForKey:mode];
  if ([modes count] > 0)
    [global setObject:modes forKey:FVModeSettingsKey];
  else
    [global removeObjectForKey:FVModeSettingsKey];
}

- (void)choose:(id)sender
{
  id value = [[sender selectedItem] representedObject];
  [self applyValues:[NSDictionary dictionaryWithObject:value ? value : (id)[NSNull null]
                                                forKey:[self keyForPopUp:sender]]];
}

/*
 * Save desktop settings together (a value, or NSNull for the theme's)
 * and apply them: a pop-up's one, or a style preset's several.
 */
/*
 * The Dock style follows a change of appearance in the NeXT style: Light
 * brings the Original NeXT Dock, GNUstep's grey tiles, and Dark takes it
 * back to the NeXT Dock's (the theme's tiles). Only as the appearance
 * changes: the Dock style can be chosen again afterwards, and the Mac and
 * Windows Docks are left alone.
 */
- (NSDictionary *)valuesFollowingAppearance:(NSDictionary *)values
{
  id appearance = [values objectForKey:FVAppearanceKey];
  if (appearance == nil || [values objectForKey:FVDockStyleKey] != nil)
    return values;
  if (appearance == [NSNull null])
    appearance = [[self class] themeDefaultForKey:FVAppearanceKey];
  if ([appearance isEqual:[[self class] effectiveValueForKey:FVAppearanceKey]])
    return values;

  NSString *dockStyle = [[self class] effectiveValueForKey:FVDockStyleKey];
  id follow = nil;
  if ([appearance isEqual:@"light"] && [dockStyle isEqual:@"nextstep"])
    follow = @"classic";
  else if ([appearance isEqual:@"dark"] && [dockStyle isEqual:@"classic"])
    follow = [[[self class] themeDefaultForKey:FVDockStyleKey] isEqual:@"nextstep"]
                 ? (id)[NSNull null] : (id)@"nextstep";
  if (follow == nil)
    return values;
  NSMutableDictionary *more = [NSMutableDictionary dictionaryWithDictionary:values];
  [more setObject:follow forKey:FVDockStyleKey];
  return more;
}

- (void)applyValues:(NSDictionary *)values
{
  NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
  NSString *mode = [[self class] windowMode];
  NSString *oldDock = [[self class] effectiveValueForKey:FVDockPositionKey];
  NSString *oldSavedDock = [[self class] savedValueForKey:FVDockPositionKey mode:mode];
  NSString *oldMenu = [[self class] effectiveValueForKey:FVMenuStyleKey];
  values = [self valuesFollowingAppearance:values];
  NSMutableArray *keys = [NSMutableArray arrayWithArray:[values allKeys]];
  NSEnumerator *e;
  NSString *key;

  e = [keys objectEnumerator];
  while ((key = [e nextObject]) != nil)
    {
      id value = [values objectForKey:key];
      NSMutableDictionary *global = AUTORELEASE ([[defaults persistentDomainForName:NSGlobalDomain]
          mutableCopy]);
      if (global == nil)
        global = [NSMutableDictionary dictionary];
      if (value == [NSNull null])
        value = nil;
      if (FVIsPerMode (key))
        [self setModeValue:value forKey:key inDomain:global];
      else if (value)
        [global setObject:value forKey:key];
      else
        [global removeObjectForKey:key];
      [defaults setPersistentDomain:global forName:NSGlobalDomain];
    }

  NSString *dock = [[self class] effectiveValueForKey:FVDockPositionKey];
  NSString *savedDock = [[self class] savedValueForKey:FVDockPositionKey mode:mode];
  NSString *menu = [[self class] effectiveValueForKey:FVMenuStyleKey];
  /* The Dock's own DockPlacement (X11's) keeps the saved position: a top
     Dock is only at the bottom while the Mac menu bar is in use. */
  if (![savedDock isEqual:oldSavedDock] || [values objectForKey:FVDockPositionKey])
    [self updateDockPlacement:savedDock];
  [defaults synchronize];

  if ([values objectForKey:FVDockPositionKey] || ![dock isEqual:oldDock])
    [self postChangeOfKey:FVDockPositionKey value:dock];
  if ([values objectForKey:FVMenuStyleKey] || ![menu isEqual:oldMenu])
    [self postChangeOfKey:FVMenuStyleKey value:menu];
  if ([values objectForKey:FVMinimizeStyleKey])
    [self postChangeOfKey:FVMinimizeStyleKey
                    value:[[self class] effectiveValueForKey:FVMinimizeStyleKey]];
  if ([values objectForKey:FVDockStyleKey])
    [self postChangeOfKey:FVDockStyleKey
                    value:[[self class] effectiveValueForKey:FVDockStyleKey]];
  if ([values objectForKey:FVAppearanceKey])
    [self postChangeOfKey:FVAppearanceKey
                    value:[[self class] effectiveValueForKey:FVAppearanceKey]];
  if ([values objectForKey:FVWindowStyleKey])
    [self postChangeOfKey:FVWindowStyleKey
                    value:[[self class] effectiveValueForKey:FVWindowStyleKey]];
  if ([values objectForKey:FVDesktopIconsKey])
    [self postChangeOfKey:FVDesktopIconsKey
                    value:[[self class] effectiveValueForKey:FVDesktopIconsKey]];
  if ([values objectForKey:FVScrollerStyleKey])
    {
      /* Running apps re-read GNUstep's keys and lay out their scrollers
         again on this notice (the NextBSD theme does it in every app). */
      [[self class] syncScrollerStyle];
      [self postChangeOfKey:FVScrollerStyleKey
                      value:[[self class] effectiveValueForKey:FVScrollerStyleKey]];
    }
  [[self class] syncFocusFollowsMouse];
  /* The menu style decides whether the Dock can be at the top; the style,
     whether there are desktop icons; the appearance, the Dock style. */
  if ([values objectForKey:FVMenuStyleKey] || [values objectForKey:FVWindowStyleKey]
      || [values objectForKey:FVDockStyleKey])
    [self refresh];
}

/* The style presets: what each sets (NSNull: the theme's default). NeXT:
   floating menus, the theme's Dock (NeXTSTEP's tiles; in Light, the
   Original NeXT Dock's grey tiles). Mac: the menu
   bar, a see-through Dock along the bottom. Windows: menus in each
   window, the taskbar along the bottom, its title bar buttons and
   scrollers. Windows always stack. ("tiling" is the Windows style's
   saved value, from when it was named for tiling.) */
- (void)choosePreset:(id)sender
{
  NSInteger preset = [sender tag];
  NSNull *theme = [NSNull null];
  NSDictionary *values;
  if (preset == 0)
    values = [NSDictionary dictionaryWithObjectsAndKeys:
        @"nextstep", FVMenuStyleKey,
        theme, FVDockPositionKey, theme, FVMinimizeStyleKey,
        [[[self class] effectiveValueForKey:FVAppearanceKey] isEqual:@"light"]
            ? (id)@"classic" : (id)theme, FVDockStyleKey,
        theme, FVScrollerStyleKey,
        theme, FVWindowStyleKey, theme, FVDesktopIconsKey, nil];
  else if (preset == 1)
    values = [NSDictionary dictionaryWithObjectsAndKeys:
        @"macmenubar", FVMenuStyleKey,
        @"bottom", FVDockPositionKey, @"dock", FVMinimizeStyleKey,
        @"mac", FVDockStyleKey, @"mac", FVScrollerStyleKey,
        @"mac", FVWindowStyleKey, theme, FVDesktopIconsKey, nil];
  else
    values = [NSDictionary dictionaryWithObjectsAndKeys:
        @"inwindow", FVMenuStyleKey, @"bottom", FVDockPositionKey,
        @"dock", FVMinimizeStyleKey, @"tiling", FVDockStyleKey,
        @"split", FVScrollerStyleKey, @"tiling", FVWindowStyleKey, theme, FVDesktopIconsKey, nil];
  [self applyValues:values];
  [self refresh];
}

+ (void)applyPreset:(NSInteger)preset appearance:(NSString *)appearance
{
  FVDesktopSettings *settings;
  NSButton *button;

  if (preset < 0 || preset > 2)
    return;
  settings = AUTORELEASE ([[self alloc] initWithFrame:NSMakeRect (0, 0, 480, 420)]);
  if ([appearance isEqual:@"dark"] || [appearance isEqual:@"light"])
    [settings applyValues:[NSDictionary dictionaryWithObject:appearance
                                                      forKey:FVAppearanceKey]];
  button = AUTORELEASE ([[NSButton alloc] initWithFrame:NSZeroRect]);
  [button setTag:preset];
  [settings choosePreset:button];
}

- (void)dealloc
{
  [NSObject cancelPreviousPerformRequestsWithTarget:self];
  [[NSNotificationCenter defaultCenter] removeObserver:self];
  [[NSDistributedNotificationCenter defaultCenter] removeObserver:self];
  RELEASE (minimizePopUp);
  RELEASE (dockPopUp);
  RELEASE (menuPopUp);
  RELEASE (dockStylePopUp);
  RELEASE (scrollerStylePopUp);
  RELEASE (desktopIconsPopUp);
  RELEASE (windowStylePopUp);
  RELEASE (appearancePopUp);
  RELEASE (presetButtons);
  RELEASE (view);
  DEALLOC;
}

@end
