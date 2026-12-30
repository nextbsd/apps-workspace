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

#import "FVBackgroundSettings.h"
#import "FVBackground.h"
#import "FVDesktopSettings.h"
#import "FVMetrics.h"

/* Solid Color's colours, by appearance. The names are what the module
   keeps (SolidColorDark, SolidColorLight) and what it draws: keep them in
   step with libs-innerspace's SolidColor.bproj/SolidColorView.m. */
typedef struct { const char *name; unsigned rgb; } FVSolidColor;
static const FVSolidColor FVDarkColors[] = {
  { "NeXT slate", 0x2b3440 }, { "Midnight blue", 0x14233a }, { "Deep teal", 0x0c2f38 },
  { "Plum", 0x2a1734 },       { "Forest", 0x13291f },        { "Black", 0x000000 },
};
static const FVSolidColor FVLightColors[] = {
  { "Gershwin grey", 0x5f6770 }, { "Steel", 0x7a8591 },
  { "Soft blue", 0x6f8aa6 },     { "Sand", 0xa59c8c },
};
#define FV_COUNT(a) (sizeof (a) / sizeof ((a)[0]))
static NSString *const FVSolidColorModule = @"SolidColor";

static NSColor *
FVColorFromRGB (unsigned rgb)
{
  return [NSColor colorWithCalibratedRed:((rgb >> 16) & 255) / 255.0
                                   green:((rgb >> 8) & 255) / 255.0
                                    blue:(rgb & 255) / 255.0
                                   alpha:1.0];
}

/* A row of colour circles, one of them chosen (ringed). Clicking one
   chooses it and sends the action. */
@interface FVColorCircles : NSView
{
  NSArray *colors;
  NSInteger selected;
  id target;
  SEL action;
}
- (void)setColors:(NSArray *)array;
- (NSInteger)selectedIndex;
- (void)setSelectedIndex:(NSInteger)index;
- (void)setTarget:(id)object;
- (void)setAction:(SEL)selector;
@end

static const CGFloat FVCircle = 26, FVCircleGap = 10, FVRing = 3;

@implementation FVColorCircles

- (void)setColors:(NSArray *)array
{
  ASSIGN (colors, array);
  [self setNeedsDisplay:YES];
}

- (NSInteger)selectedIndex
{
  return selected;
}

- (void)setSelectedIndex:(NSInteger)index
{
  selected = index;
  [self setNeedsDisplay:YES];
}

- (void)setTarget:(id)object
{
  target = object;
}

- (void)setAction:(SEL)selector
{
  action = selector;
}

- (NSRect)circleRect:(NSUInteger)i
{
  return NSMakeRect (FVRing + i * (FVCircle + FVCircleGap),
                     (NSHeight ([self bounds]) - FVCircle) / 2, FVCircle, FVCircle);
}

- (void)drawRect:(NSRect)rect
{
  NSUInteger i;
  for (i = 0; i < [colors count]; i++)
    {
      NSRect r = [self circleRect:i];
      [(NSColor *)[colors objectAtIndex:i] set];
      [[NSBezierPath bezierPathWithOvalInRect:r] fill];
      /* An edge, so the darkest colours show on a dark panel. */
      [[NSColor colorWithCalibratedWhite:0.5 alpha:0.6] set];
      NSBezierPath *edge = [NSBezierPath bezierPathWithOvalInRect:NSInsetRect (r, 0.5, 0.5)];
      [edge setLineWidth:1];
      [edge stroke];
      if ((NSInteger)i == selected)
        {
          NSBezierPath *ring =
              [NSBezierPath bezierPathWithOvalInRect:NSInsetRect (r, -FVRing + 1, -FVRing + 1)];
          [ring setLineWidth:2];
          [[NSColor selectedControlColor] set];
          [ring stroke];
        }
    }
}

- (BOOL)acceptsFirstMouse:(NSEvent *)event
{
  return YES;
}

- (void)mouseDown:(NSEvent *)event
{
  NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
  NSUInteger i;
  for (i = 0; i < [colors count]; i++)
    if (NSPointInRect (p, NSInsetRect ([self circleRect:i], -FVRing, -FVRing)))
      {
        [self setSelectedIndex:i];
        if (target != nil && action != NULL)
          [target performSelector:action withObject:self];
        return;
      }
}

- (void)dealloc
{
  RELEASE (colors);
  DEALLOC;
}

@end

/* Seconds between frames: the slider's ends, and the background's
   default (InnerSpace's). Modules that need a pace of their own keep it. */
static const double FVFastestFrames = 0.01;
static const double FVSlowestFrames = 0.5;
static const double FVDefaultFrames = 0.1;

static NSTextField *
FVBackgroundLabel (NSRect frame, NSString *text)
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

@implementation FVBackgroundSettings

- (id)initWithFrame:(NSRect)frame
{
  if ((self = [super init]) == nil)
    return nil;
  view = [[NSView alloc] initWithFrame:frame];
  CGFloat top = NSHeight (frame) - FVBoxInset;
  /* The note at the bottom, two lines; the list down to it. */
  CGFloat noteHeight = 36;
  CGFloat listBottom = FVBoxInset + noteHeight + FVStackGap;

  [view addSubview:FVBackgroundLabel (NSMakeRect (FVBoxInset, top - FVFieldHeight, 220,
                                                  FVFieldHeight),
                                      NSLocalizedString(@"Desktop background:", nil))];
  NSScrollView *scroll = AUTORELEASE ([[NSScrollView alloc]
      initWithFrame:NSMakeRect (FVBoxInset, listBottom, 220,
                                top - FVFieldHeight - FVLabelGap - listBottom)]);
  [scroll setHasVerticalScroller:YES];
  [scroll setBorderType:NSBezelBorder];
  moduleTable = [[NSTableView alloc] initWithFrame:[[scroll contentView] bounds]];
  NSTableColumn *column = AUTORELEASE ([[NSTableColumn alloc] initWithIdentifier:@"name"]);
  [column setWidth:NSWidth ([[scroll contentView] bounds])];
  [column setEditable:NO];
  [moduleTable addTableColumn:column];
  [moduleTable setHeaderView:nil];
  [moduleTable setAllowsEmptySelection:NO];
  [moduleTable setDataSource:self];
  [moduleTable setDelegate:self];
  [scroll setDocumentView:moduleTable];
  [view addSubview:scroll];

  /* The second column, a group's gap from the list. */
  CGFloat x = FVBoxInset + 220 + FVMargin, width = NSWidth (frame) - x - FVBoxInset;
  CGFloat y = top - FVFieldHeight; /* the bottom of the row laid out */
  CGFloat tick = 14; /* a slider's end labels, in the 10-point font */
  [view addSubview:FVBackgroundLabel (NSMakeRect (x, y, width, FVFieldHeight), NSLocalizedString(@"Speed:", nil))];
  y -= FVLabelGap + FVFieldHeight;
  speedSlider = [[NSSlider alloc] initWithFrame:NSMakeRect (x, y, width, FVFieldHeight)];
  /* Faster to the right: the slider runs over the negated delay. */
  [speedSlider setMinValue:-FVSlowestFrames];
  [speedSlider setMaxValue:-FVFastestFrames];
  [speedSlider setTarget:self];
  [speedSlider setAction:@selector (chooseSpeed:)];
  [view addSubview:speedSlider];
  y -= tick;
  NSTextField *slow = FVBackgroundLabel (NSMakeRect (x, y, 60, tick), NSLocalizedString(@"Slow", nil));
  [slow setFont:[NSFont systemFontOfSize:10]];
  [view addSubview:slow];
  NSTextField *fast = FVBackgroundLabel (NSMakeRect (x + width - 60, y, 60, tick), NSLocalizedString(@"Fast", nil));
  [fast setFont:[NSFont systemFontOfSize:10]];
  [fast setAlignment:NSRightTextAlignment];
  [view addSubview:fast];

  y -= FVGroupGap + FVCheckHeight;
  everyDisplayCheckbox = [[NSButton alloc]
      initWithFrame:NSMakeRect (x, y, width, FVCheckHeight)];
  [everyDisplayCheckbox setButtonType:NSSwitchButton];
  [everyDisplayCheckbox setTitle:NSLocalizedString(@"Show on every display", nil)];
  [everyDisplayCheckbox setTarget:self];
  [everyDisplayCheckbox setAction:@selector (chooseEveryDisplay:)];
  [view addSubview:everyDisplayCheckbox];

  y -= FVStackGap;
  optionsButton = [[NSButton alloc]
      initWithFrame:NSMakeRect (x, y - FVButtonHeight, 140, FVButtonHeight)];
  [optionsButton setTitle:NSLocalizedString(@"Options…", nil)];
  [optionsButton setTarget:self];
  [optionsButton setAction:@selector (showOptions:)];
  [view addSubview:optionsButton];

  /* Solid Color: its colours in place of Options. */
  y -= FVFieldHeight;
  colorLabel = RETAIN (FVBackgroundLabel (NSMakeRect (x, y, width, FVFieldHeight),
                                          NSLocalizedString(@"Color:", nil)));
  [view addSubview:colorLabel];
  colorCircles = [[FVColorCircles alloc]
      initWithFrame:NSMakeRect (x - FVRing, y - FVLabelGap - (FVCircle + 2 * FVRing),
                                width + FVRing, FVCircle + 2 * FVRing)];
  y -= FVLabelGap + FVCircle + 2 * FVRing + FVFieldHeight;
  [colorCircles setTarget:self];
  [colorCircles setAction:@selector (chooseColor:)];
  [view addSubview:colorCircles];
  colorName = RETAIN (FVBackgroundLabel (NSMakeRect (x, y, width, FVFieldHeight), @""));
  [view addSubview:colorName];
  /* Dark or Light changes the colours on offer. */
  [[NSDistributedNotificationCenter defaultCenter]
      addObserver:self
         selector:@selector (desktopSettingsChanged:)
             name:FVDesktopSettingsChangedNotification
           object:nil];

  [view addSubview:FVBackgroundLabel (NSMakeRect (FVBoxInset, FVBoxInset,
                                                  NSWidth (frame) - 2 * FVBoxInset,
                                                  noteHeight),
                                      NSLocalizedString(@"Backgrounds are InnerSpace modules, installed in\n"
                                      @"Library/InnerSpace. Changes apply at once.", nil))];
  return self;
}

- (NSView *)view
{
  return view;
}

- (void)refresh
{
  /* Showing the saved module selects its row: that's no choice to save. */
  refreshing = YES;
  ASSIGN (modules, [FVBackground moduleNames]);
  [moduleTable reloadData];
  NSString *current = [FVBackground settingForKey:@"currentModule"];
  NSUInteger row = [modules indexOfObject:current ? current : @"SolidColor"];
  if (row != NSNotFound)
    {
      [moduleTable selectRow:row byExtendingSelection:NO];
      [moduleTable scrollRowToVisible:row];
    }
  id speed = [FVBackground settingForKey:@"runSpeed"];
  [speedSlider setDoubleValue:-(speed ? [speed doubleValue] : FVDefaultFrames)];
  id everywhere = [FVBackground settingForKey:@"moduleOnEveryDisplay"];
  [everyDisplayCheckbox setState:(everywhere == nil || [everywhere boolValue]) ? NSOnState
                                                                               : NSOffState];
  [self showOptionsFor:current ? current : FVSolidColorModule];
  refreshing = NO;
}

- (BOOL)isLight
{
  return [[FVDesktopSettings effectiveValueForKey:@"NBAppearance"] isEqual:@"light"];
}

/* Solid Color shows its colours; any other module, its Options button. */
- (void)showOptionsFor:(NSString *)module
{
  BOOL solid = [module isEqual:FVSolidColorModule];
  [optionsButton setHidden:solid];
  [colorLabel setHidden:!solid];
  [colorCircles setHidden:!solid];
  [colorName setHidden:!solid];
  if (!solid)
    return;
  BOOL light = [self isLight];
  const FVSolidColor *palette = light ? FVLightColors : FVDarkColors;
  NSUInteger count = light ? FV_COUNT (FVLightColors) : FV_COUNT (FVDarkColors);
  NSString *saved = [FVBackground settingForKey:light ? @"SolidColorLight" : @"SolidColorDark"];
  NSMutableArray *colors = [NSMutableArray array];
  NSUInteger i, chosen = 0;
  for (i = 0; i < count; i++)
    {
      [colors addObject:FVColorFromRGB (palette[i].rgb)];
      if ([saved isEqual:[NSString stringWithUTF8String:palette[i].name]])
        chosen = i;
    }
  [colorLabel setStringValue:light ? NSLocalizedString(@"Color in Light:", nil) : NSLocalizedString(@"Color in Dark:", nil)];
  [colorCircles setColors:colors];
  [colorCircles setSelectedIndex:chosen];
  [colorName setStringValue:[NSString stringWithUTF8String:palette[chosen].name]];
}

- (void)chooseColor:(id)sender
{
  BOOL light = [self isLight];
  const FVSolidColor *palette = light ? FVLightColors : FVDarkColors;
  NSString *name = [NSString stringWithUTF8String:palette[[sender selectedIndex]].name];
  [colorName setStringValue:name];
  [FVBackground setSetting:name forKey:light ? @"SolidColorLight" : @"SolidColorDark"];
}

- (void)desktopSettingsChanged:(NSNotification *)note
{
  if ([[[note userInfo] objectForKey:@"key"] isEqual:@"NBAppearance"])
    [self showOptionsFor:[FVBackground settingForKey:@"currentModule"]];
}

- (NSInteger)numberOfRowsInTableView:(NSTableView *)table
{
  return [modules count];
}

- (id)tableView:(NSTableView *)table
    objectValueForTableColumn:(NSTableColumn *)column
                          row:(NSInteger)row
{
  return [modules objectAtIndex:row];
}

- (void)tableViewSelectionDidChange:(NSNotification *)note
{
  NSInteger row = [moduleTable selectedRow];
  if (refreshing || row < 0 || row >= (NSInteger)[modules count])
    return;
  NSString *module = [modules objectAtIndex:row];
  if (![module isEqual:[FVBackground settingForKey:@"currentModule"]])
    [FVBackground setSetting:module forKey:@"currentModule"];
  [self showOptionsFor:module];
}

- (void)chooseSpeed:(id)sender
{
  [FVBackground setSetting:[NSNumber numberWithFloat:-[sender doubleValue]]
                    forKey:@"runSpeed"];
}

- (void)chooseEveryDisplay:(id)sender
{
  [FVBackground setSetting:[NSNumber numberWithBool:[sender state] == NSOnState]
                    forKey:@"moduleOnEveryDisplay"];
}

- (void)showOptions:(id)sender
{
  [FVBackground showOptions];
}

- (void)dealloc
{
  [[NSDistributedNotificationCenter defaultCenter] removeObserver:self];
  RELEASE (colorLabel);
  RELEASE (colorName);
  RELEASE (colorCircles);
  RELEASE (moduleTable);
  RELEASE (speedSlider);
  RELEASE (everyDisplayCheckbox);
  RELEASE (optionsButton);
  RELEASE (modules);
  RELEASE (view);
  DEALLOC;
}

@end
