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

#import "FVDockSettings.h"
#import "FVBackground.h"
#import "FVMetrics.h"

static NSString *const FVDockDomain = @"Dock";
static NSString *const FVSettingsChangedNotification = @"org.nextbsd.SettingsChanged";
/* The Dock's extras (apps-dock DockExtrasSettings.h). */
static NSString *const FVExtrasHiddenKey = @"DockExtrasHidden";
static NSString *const FVSetExtraHiddenNotification = @"org.nextbsd.Dock.SetExtraHidden";
static NSString *const FVExtrasChangedNotification = @"org.nextbsd.Dock.ExtrasChanged";

/* The Dock's keys (apps-dock DockPreferences.m). */
static NSString *const FVDockScaleKey = @"DockScale";
static NSString *const FVMagnifyKey = @"DockMagnifiesHoveredIcons";
static NSString *const FVHoverScaleKey = @"DockHoverIconScale";
static NSString *const FVDotsKey = @"DockRunningIndicatorMode";
static NSString *const FVBounceLaunchKey = @"DockWigglesOnLaunch";
static NSString *const FVBounceAttentionKey = @"DockWigglesOnAttentionRequest";
static NSString *const FVSingleClickKey = @"DockSingleClickLaunchesApplications";

/* The Dock's defaults for what it hasn't saved. */
static NSDictionary *
FVDockDefaults (void)
{
  static NSDictionary *defaults;
  if (defaults == nil)
    defaults = [[NSDictionary alloc] initWithObjectsAndKeys:
        [NSNumber numberWithFloat:1.0], FVDockScaleKey,
        [NSNumber numberWithBool:NO], FVMagnifyKey,
        [NSNumber numberWithFloat:1.2], FVHoverScaleKey,
        [NSNumber numberWithInt:0], FVDotsKey,
        [NSNumber numberWithBool:YES], FVBounceLaunchKey,
        [NSNumber numberWithBool:YES], FVBounceAttentionKey,
        [NSNumber numberWithBool:NO], FVSingleClickKey,
        [NSArray array], FVExtrasHiddenKey, nil];
  return defaults;
}

/* The extras that ship with the Dock, in its order. */
static NSArray *
FVExtras (void)
{
  return [NSArray arrayWithObjects:
      [NSArray arrayWithObjects:@"org.nextbsd.dockextra.wifi", @"WLAN", nil],
      [NSArray arrayWithObjects:@"org.nextbsd.dockextra.bluetooth", NSLocalizedString(@"Bluetooth", nil), nil],
      [NSArray arrayWithObjects:@"org.nextbsd.dockextra.battery", NSLocalizedString(@"Battery", nil), nil],
      [NSArray arrayWithObjects:@"org.nextbsd.dockextra.sound", NSLocalizedString(@"Sound", nil), nil],
      [NSArray arrayWithObjects:@"org.nextbsd.dockextra.input", NSLocalizedString(@"Input source", nil), nil],
      [NSArray arrayWithObjects:@"org.nextbsd.dockextra.clock", NSLocalizedString(@"Clock", nil), nil], nil];
}

static NSTextField *
FVDockLabel (NSRect frame, NSString *text)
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

@implementation FVDockSettings

+ (id)dockValueForKey:(NSString *)key
{
  id value = [FVDefaultsDomainOnDisk (FVDockDomain) objectForKey:key];
  return value ? value : [FVDockDefaults () objectForKey:key];
}

/* A running Dock answers to its name (every GNUstep app registers it). */
+ (BOOL)dockIsRunning
{
  return [NSConnection connectionWithRegisteredName:FVDockDomain host:@""] != nil;
}

/* The Dock saves its whole domain (its kept apps too), so while it runs
   only it writes there: it's told, and saves what it applies. */
+ (void)saveDockValues:(NSDictionary *)values
{
  if ([self dockIsRunning])
    return;
  NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
  NSMutableDictionary *dock =
      [NSMutableDictionary dictionaryWithDictionary:FVDefaultsDomainOnDisk (FVDockDomain)];
  [dock addEntriesFromDictionary:values];
  [defaults setPersistentDomain:dock forName:FVDockDomain];
  [defaults synchronize];
}

+ (void)setDockValues:(NSDictionary *)values
{
  [self saveDockValues:values];
  /* The values go along: the Dock may not read back what another
     process saved in its domain. */
  [[NSDistributedNotificationCenter defaultCenter]
      postNotificationName:FVSettingsChangedNotification
                    object:nil
                  userInfo:[NSDictionary dictionaryWithObjectsAndKeys:FVDockDomain, @"domain",
                                                                      [values allKeys], @"keys",
                                                                      values, @"values", nil]
        deliverImmediately:YES];
}

- (NSButton *)checkboxWithTitle:(NSString *)title frame:(NSRect)frame action:(SEL)action
{
  NSButton *box = [[NSButton alloc] initWithFrame:frame];
  [box setButtonType:NSSwitchButton];
  [box setTitle:title];
  [box setTarget:self];
  [box setAction:action];
  [view addSubview:box];
  return box;
}

- (NSSlider *)sliderWithFrame:(NSRect)frame min:(double)min max:(double)max
{
  NSSlider *slider = [[NSSlider alloc] initWithFrame:frame];
  [slider setMinValue:min];
  [slider setMaxValue:max];
  [slider setTarget:self];
  [slider setAction:@selector (choose:)];
  [view addSubview:slider];
  return slider;
}

- (id)initWithFrame:(NSRect)frame
{
  if ((self = [super init]) == nil)
    return nil;
  view = [[NSView alloc] initWithFrame:frame];
  /* y is the bottom of the row being laid out, from the top down. */
  CGFloat y = NSHeight (frame) - FVBoxInset - FVFieldHeight;
  CGFloat labelWidth = 152;
  CGFloat x = FVBoxInset + labelWidth + FVLabelGap;
  CGFloat width = NSWidth (frame) - x - FVBoxInset;
  CGFloat tick = 14; /* a slider's end labels, in the 10-point font */

  NSTextField *label = FVDockLabel (NSMakeRect (FVBoxInset, y, labelWidth, FVFieldHeight),
                                    NSLocalizedString(@"Size:", nil));
  [label setAlignment:NSRightTextAlignment];
  [view addSubview:label];
  sizeSlider = [self sliderWithFrame:NSMakeRect (x, y, width, FVFieldHeight) min:0.5 max:1.5];
  NSTextField *smallLabel = FVDockLabel (NSMakeRect (x, y - tick, 60, tick), NSLocalizedString(@"Small", nil));
  [smallLabel setFont:[NSFont systemFontOfSize:10]];
  [view addSubview:smallLabel];
  NSTextField *large = FVDockLabel (NSMakeRect (x + width - 60, y - tick, 60, tick), NSLocalizedString(@"Large", nil));
  [large setFont:[NSFont systemFontOfSize:10]];
  [large setAlignment:NSRightTextAlignment];
  [view addSubview:large];

  y -= tick + FVStackGap + FVFieldHeight;
  magnifyCheckbox = [self checkboxWithTitle:NSLocalizedString(@"Magnification:", nil)
                                      frame:NSMakeRect (FVBoxInset, y + 2, labelWidth,
                                                        FVCheckHeight)
                                     action:@selector (choose:)];
  magnifySlider = [self sliderWithFrame:NSMakeRect (x, y, width, FVFieldHeight)
                                    min:1.0 max:1.5];

  /* The two sizes back to the Dock's own; magnification stays on or off. */
  y -= FVStackGap + FVButtonHeight;
  resetButton = [[NSButton alloc] initWithFrame:NSMakeRect (x, y, 160, FVButtonHeight)];
  [resetButton setTitle:NSLocalizedString(@"Restore Defaults", nil)];
  [resetButton setTarget:self];
  [resetButton setAction:@selector (restoreSizes:)];
  [view addSubview:resetButton];

  y -= FVGroupGap + FVFieldHeight;
  label = FVDockLabel (NSMakeRect (FVBoxInset, y, labelWidth, FVFieldHeight), NSLocalizedString(@"Dots:", nil));
  [label setAlignment:NSRightTextAlignment];
  [view addSubview:label];
  dotsPopUp = [[NSPopUpButton alloc] initWithFrame:NSMakeRect (x, y, width, FVFieldHeight)
                                         pullsDown:NO];
  [dotsPopUp addItemWithTitle:NSLocalizedString(@"Under open applications", nil)];
  [dotsPopUp addItemWithTitle:NSLocalizedString(@"Under applications not open", nil)];
  [dotsPopUp setTarget:self];
  [dotsPopUp setAction:@selector (choose:)];
  [view addSubview:dotsPopUp];

  y -= FVStackGap + FVCheckHeight;
  bounceLaunchCheckbox = [self checkboxWithTitle:NSLocalizedString(@"Animate opening applications", nil)
                                           frame:NSMakeRect (x, y, width, FVCheckHeight)
                                          action:@selector (choose:)];
  y -= FVCheckSpacing;
  bounceAttentionCheckbox = [self checkboxWithTitle:NSLocalizedString(@"Bounce when an application needs attention", nil)
                                              frame:NSMakeRect (x, y, width, FVCheckHeight)
                                             action:@selector (choose:)];
  y -= FVCheckSpacing;
  singleClickCheckbox = [self checkboxWithTitle:NSLocalizedString(@"Open applications with a single click", nil)
                                          frame:NSMakeRect (x, y, width, FVCheckHeight)
                                         action:@selector (choose:)];

  /* Status extras: in the Dock, or in the menu bar in the Mac menu style. */
  y -= FVGroupGap + FVFieldHeight;
  NSTextField *heading = FVDockLabel (NSMakeRect (FVBoxInset, y, 300, FVFieldHeight),
                                      NSLocalizedString(@"Status extras", nil));
  [heading setFont:[NSFont boldSystemFontOfSize:0]];
  [view addSubview:heading];
  y -= FVFieldHeight;
  [view addSubview:FVDockLabel (NSMakeRect (FVBoxInset, y, NSWidth (frame) - 2 * FVBoxInset,
                                            FVFieldHeight),
                                NSLocalizedString(@"Show in the Dock or menu bar:", nil))];
  y -= FVLabelGap;
  extraCheckboxes = [[NSMutableArray alloc] init];
  NSArray *extras = FVExtras ();
  NSUInteger i, rows = ([extras count] + 1) / 2;
  CGFloat column = (NSWidth (frame) - 3 * FVBoxInset) / 2;
  for (i = 0; i < [extras count]; i++)
    {
      NSArray *extra = [extras objectAtIndex:i];
      NSRect box = NSMakeRect (2 * FVBoxInset + (i / rows) * column,
                               y - FVCheckHeight - FVCheckSpacing * (i % rows),
                               column - FVBoxInset, FVCheckHeight);
      NSButton *checkbox = [self checkboxWithTitle:[extra objectAtIndex:1]
                                             frame:box
                                            action:@selector (chooseExtra:)];
      [checkbox setTag:i];
      [extraCheckboxes addObject:checkbox];
      RELEASE (checkbox);
    }

  /* The Dock answers every change to its extras, its own included. */
  [[NSDistributedNotificationCenter defaultCenter]
      addObserver:self
         selector:@selector (extrasDidChange:)
             name:FVExtrasChangedNotification
           object:nil];
  [self refresh];
  return self;
}

- (NSView *)view
{
  return view;
}

- (void)showHiddenExtras:(NSArray *)hidden
{
  NSEnumerator *e = [extraCheckboxes objectEnumerator];
  NSButton *checkbox;
  while ((checkbox = [e nextObject]) != nil)
    [checkbox setState:[hidden containsObject:[[FVExtras () objectAtIndex:[checkbox tag]]
                                                  objectAtIndex:0]]
                           ? NSOffState
                           : NSOnState];
}

- (void)refresh
{
  Class c = [self class];
  [sizeSlider setDoubleValue:[[c dockValueForKey:FVDockScaleKey] doubleValue]];
  BOOL magnifies = [[c dockValueForKey:FVMagnifyKey] boolValue];
  [magnifyCheckbox setState:magnifies ? NSOnState : NSOffState];
  [magnifySlider setDoubleValue:[[c dockValueForKey:FVHoverScaleKey] doubleValue]];
  [magnifySlider setEnabled:magnifies];
  [dotsPopUp selectItemAtIndex:[[c dockValueForKey:FVDotsKey] intValue] == 1 ? 1 : 0];
  [bounceLaunchCheckbox setState:[[c dockValueForKey:FVBounceLaunchKey] boolValue] ? NSOnState
                                                                                   : NSOffState];
  [bounceAttentionCheckbox setState:[[c dockValueForKey:FVBounceAttentionKey] boolValue]
                                        ? NSOnState
                                        : NSOffState];
  [singleClickCheckbox setState:[[c dockValueForKey:FVSingleClickKey] boolValue] ? NSOnState
                                                                                 : NSOffState];
  [self showHiddenExtras:[c dockValueForKey:FVExtrasHiddenKey]];
}

- (void)restoreSizes:(id)sender
{
  NSDictionary *defaults = FVDockDefaults ();
  NSDictionary *values = [NSDictionary dictionaryWithObjectsAndKeys:
      [defaults objectForKey:FVDockScaleKey], FVDockScaleKey,
      [defaults objectForKey:FVHoverScaleKey], FVHoverScaleKey, nil];
  [sizeSlider setDoubleValue:[[values objectForKey:FVDockScaleKey] doubleValue]];
  [magnifySlider setDoubleValue:[[values objectForKey:FVHoverScaleKey] doubleValue]];
  [[self class] setDockValues:values];
}

- (void)choose:(id)sender
{
  NSString *key = nil;
  id value = nil;
  if (sender == sizeSlider)
    key = FVDockScaleKey, value = [NSNumber numberWithFloat:[sender floatValue]];
  else if (sender == magnifyCheckbox)
    {
      key = FVMagnifyKey, value = [NSNumber numberWithBool:[sender state] == NSOnState];
      [magnifySlider setEnabled:[sender state] == NSOnState];
    }
  else if (sender == magnifySlider)
    key = FVHoverScaleKey, value = [NSNumber numberWithFloat:[sender floatValue]];
  else if (sender == dotsPopUp)
    key = FVDotsKey, value = [NSNumber numberWithInt:[sender indexOfSelectedItem]];
  else if (sender == bounceLaunchCheckbox)
    key = FVBounceLaunchKey, value = [NSNumber numberWithBool:[sender state] == NSOnState];
  else if (sender == bounceAttentionCheckbox)
    key = FVBounceAttentionKey, value = [NSNumber numberWithBool:[sender state] == NSOnState];
  else if (sender == singleClickCheckbox)
    key = FVSingleClickKey, value = [NSNumber numberWithBool:[sender state] == NSOnState];
  if (key)
    [[self class] setDockValues:[NSDictionary dictionaryWithObject:value forKey:key]];
}

/* Ask the Dock, which owns the list; with no Dock running, the list is
   saved here and read when the Dock starts. */
- (void)chooseExtra:(id)sender
{
  BOOL hidden = [sender state] != NSOnState;
  NSString *identifier = [[FVExtras () objectAtIndex:[sender tag]] objectAtIndex:0];
  NSMutableArray *list = [NSMutableArray arrayWithArray:
      [[self class] dockValueForKey:FVExtrasHiddenKey]];
  [list removeObject:identifier];
  if (hidden)
    [list addObject:identifier];
  [[self class] saveDockValues:[NSDictionary dictionaryWithObject:list forKey:FVExtrasHiddenKey]];
  [[NSDistributedNotificationCenter defaultCenter]
      postNotificationName:FVSetExtraHiddenNotification
                    object:nil
                  userInfo:[NSDictionary dictionaryWithObjectsAndKeys:identifier, @"identifier",
                                                                      [NSNumber numberWithBool:hidden],
                                                                      @"hidden", nil]
        deliverImmediately:YES];
}

- (void)extrasDidChange:(NSNotification *)note
{
  id hidden = [[note userInfo] objectForKey:@"hidden"];
  if ([hidden isKindOfClass:[NSArray class]])
    [self showHiddenExtras:hidden];
}

- (void)dealloc
{
  [[NSDistributedNotificationCenter defaultCenter] removeObserver:self];
  RELEASE (sizeSlider);
  RELEASE (magnifyCheckbox);
  RELEASE (magnifySlider);
  RELEASE (dotsPopUp);
  RELEASE (bounceLaunchCheckbox);
  RELEASE (bounceAttentionCheckbox);
  RELEASE (singleClickCheckbox);
  RELEASE (resetButton);
  RELEASE (extraCheckboxes);
  RELEASE (view);
  DEALLOC;
}

@end
