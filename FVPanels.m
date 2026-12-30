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

#import "FVPanels.h"
#import "FVLauncher.h"
#import "FVMetrics.h"

/* Escape presses the panel's Cancel button, even while a text field edits. */
@implementation FVDialogPanel

- (void)sendEvent:(NSEvent *)event
{
  if ([event type] == NSKeyDown && [[event charactersIgnoringModifiers] isEqual:@"\e"])
    {
      NSArray *views = [[self contentView] subviews];
      NSUInteger i;
      for (i = 0; i < [views count]; i++)
        {
          id view = [views objectAtIndex:i];
          if ([view isKindOfClass:[NSButton class]] && [[view keyEquivalent] isEqual:@"\e"])
            {
              [view performClick:self];
              return;
            }
        }
    }
  [super sendEvent:event];
}

@end

/* Dialog text stays legible and unselected on light and dark themes: a
   selectable label becomes first responder and is drawn selected. */
NSColor *
FVDialogTextColor (NSWindow *window)
{
  NSColor *background = [[window backgroundColor]
      colorUsingColorSpaceName:NSCalibratedRGBColorSpace];
  CGFloat brightness = background ? ([background redComponent] + [background greenComponent]
                                      + [background blueComponent]) / 3 : 1;
  return [NSColor colorWithCalibratedWhite:brightness < .5 ? .94 : .12 alpha:1];
}

/* Bounded modal sessions also observe programmatic completion while no X
   events arrive (GNUstep's blocking modal peek otherwise waits indefinitely). */
NSInteger
FVRunModalPanel (NSPanel *panel)
{
  /* GUI's public session type is opaque, but libobjc2 sees the implementation's
     complete struct encoding. Use untyped selectors with the verified pointer
     ABI to avoid false typed-selector mismatch diagnostics. */
  SEL beginSelector = NSSelectorFromString (@"beginModalSessionForWindow:");
  SEL runSelector = NSSelectorFromString (@"runModalSession:");
  SEL endSelector = NSSelectorFromString (@"endModalSession:");
  NSModalSession (*beginSession) (id, SEL, NSWindow *)
      = (void *)[NSApp methodForSelector:beginSelector];
  NSInteger (*runSession) (id, SEL, NSModalSession) = (void *)[NSApp methodForSelector:runSelector];
  void (*endSession) (id, SEL, NSModalSession) = (void *)[NSApp methodForSelector:endSelector];
  NSModalSession session = beginSession (NSApp, beginSelector, panel);
  NSInteger result = NSRunContinuesResponse;
  while ((result = runSession (NSApp, runSelector, session)) == NSRunContinuesResponse)
    [[NSRunLoop currentRunLoop] runMode:NSModalPanelRunLoopMode
                             beforeDate:[NSDate dateWithTimeIntervalSinceNow:.02]];
  endSession (NSApp, endSelector, session);
  [panel orderOut:nil];
  return result;
}


NSString *
FVSizeString (unsigned long long bytes)
{
  if (bytes < 1000)
    return [NSString stringWithFormat:bytes == 1 ? NSLocalizedString(@"%llu byte", nil) : NSLocalizedString(@"%llu bytes", nil), bytes];
  NSArray *units = [NSArray arrayWithObjects:@"KB", @"MB", @"GB", @"TB", @"PB", nil];
  double value = bytes / 1000.0;
  NSUInteger unit = 0;
  while (value >= 999.95 && unit + 1 < [units count])
    {
      value /= 1000;
      unit++;
    }
  return [NSString stringWithFormat:value < 10 ? @"%.1f %@" : @"%.0f %@", value,
                                    [units objectAtIndex:unit]];
}

/* 40,001 */
static NSString *
FVCountString (unsigned long long count)
{
  static NSNumberFormatter *formatter = nil;
  if (!formatter)
    {
      formatter = [[NSNumberFormatter alloc] init];
      [formatter setNumberStyle:NSNumberFormatterDecimalStyle];
    }
  return [formatter stringFromNumber:[NSNumber numberWithUnsignedLongLong:count]];
}

static NSTextField *
FVPanelLabel (NSRect frame, NSString *text, NSFont *font)
{
  NSTextField *field = AUTORELEASE ([[NSTextField alloc] initWithFrame:frame]);
  [field setEditable:NO];
  [field setSelectable:NO];
  [field setBezeled:NO];
  [field setBordered:NO];
  [field setDrawsBackground:NO];
  [field setFont:font];
  [[field cell] setLineBreakMode:NSLineBreakByTruncatingMiddle];
  [field setStringValue:text];
  return field;
}

/* A row: the title, the bar with Stop beside it, the detail line; each
   row has the window's margins (nextbsd/nextbsd#871). */
static const CGFloat FVProgressWidth = 480;
#define FVProgressRowHeight (FVTopMargin + FVFieldHeight + FVLabelGap + FVButtonHeight \
                             + FVLabelGap + 20 + FVBottomMargin)
/* Quick operations finish before the panel would appear. */
static const NSTimeInterval FVProgressDelay = .6;

@interface FVProgressRow : NSObject
{
@public
  id operation;
  id owner;
  NSView *view;
  NSTextField *title;
  NSTextField *detail;
  NSProgressIndicator *bar;
  NSButton *stop;
  BOOL shown;
}
@end

@implementation FVProgressRow

- (void)dealloc
{
  RELEASE (operation);
  RELEASE (view);
  DEALLOC;
}

@end

static NSString *
FVItemsPhrase (NSArray *sources)
{
  if ([sources count] == 1 && [[sources objectAtIndex:0] isKindOfClass:[NSString class]])
    return [NSString stringWithFormat:@"“%@”", [[sources objectAtIndex:0] lastPathComponent]];
  return [NSString stringWithFormat:NSLocalizedString(@"%lu items", nil), (unsigned long)[sources count]];
}

@implementation FVProgressPanel

+ (FVProgressPanel *)sharedPanel
{
  static FVProgressPanel *shared = nil;
  if (!shared)
    shared = [[FVProgressPanel alloc] init];
  return shared;
}

- (id)init
{
  if ((self = [super init]))
    rows = [[NSMutableArray alloc] init];
  return self;
}

- (NSPanel *)panel
{
  return panel;
}

- (FVProgressRow *)rowForOperation:(id)operation
{
  NSUInteger i;
  for (i = 0; i < [rows count]; i++)
    if (((FVProgressRow *)[rows objectAtIndex:i])->operation == operation)
      return [rows objectAtIndex:i];
  return nil;
}

/* Rows stack from the top; the panel keeps its top edge as rows come and go. */
- (void)layout
{
  NSUInteger count = 0, i;
  for (i = 0; i < [rows count]; i++)
    if (((FVProgressRow *)[rows objectAtIndex:i])->shown)
      count++;
  if (!count)
    {
      [panel orderOut:nil];
      return;
    }
  if (!panel)
    {
      panel = [[NSPanel alloc]
          initWithContentRect:NSMakeRect (0, 0, FVProgressWidth, FVProgressRowHeight)
                    styleMask:NSTitledWindowMask
                      backing:NSBackingStoreBuffered
                        defer:NO];
      [panel setTitle:NSLocalizedString(@"Processes", nil)];
      [panel setReleasedWhenClosed:NO];
      [panel setBecomesKeyOnlyIfNeeded:YES];
      [panel setHidesOnDeactivate:NO];
      [panel center];
    }
  BOOL visible = [panel isVisible];
  NSRect frame = [panel frame];
  NSRect content = [panel contentRectForFrameRect:frame];
  CGFloat top = NSMaxY (content);
  content.size = NSMakeSize (FVProgressWidth, count * FVProgressRowHeight);
  content.origin.y = top - content.size.height;
  [panel setFrame:[panel frameRectForContentRect:content] display:NO];
  NSView *contentView = [panel contentView];
  CGFloat y = count * FVProgressRowHeight;
  for (i = 0; i < [rows count]; i++)
    {
      FVProgressRow *row = [rows objectAtIndex:i];
      if (!row->shown)
        continue;
      y -= FVProgressRowHeight;
      [row->view setFrameOrigin:NSMakePoint (0, y)];
      if ([row->view superview] != contentView)
        [contentView addSubview:row->view];
    }
  [contentView setNeedsDisplay:YES];
  if (!visible)
    [panel orderFront:nil];
}

- (void)beginOperation:(id)operation
                  kind:(NSString *)kind
               sources:(NSArray *)sources
           destination:(NSString *)destination
                 owner:(id)owner
{
  NSString *items = FVItemsPhrase (sources);
  NSString *folder = [NSString stringWithFormat:@"“%@”", [destination lastPathComponent]];
  NSString *text;
  if ([kind isEqual:@"copy"])
    text = [NSString stringWithFormat:NSLocalizedString(@"Copying %@ to %@", nil), items, folder];
  else if ([kind isEqual:@"move"])
    text = [NSString stringWithFormat:NSLocalizedString(@"Moving %@ to %@", nil), items, folder];
  else if ([kind isEqual:@"restore"])
    text = [NSString stringWithFormat:NSLocalizedString(@"Restoring %@ to %@", nil), items, folder];
  else if ([kind isEqual:@"duplicate"])
    text = [NSString stringWithFormat:NSLocalizedString(@"Duplicating %@", nil), items];
  else if ([kind isEqual:@"trash"])
    text = [NSString stringWithFormat:NSLocalizedString(@"Moving %@ to the Trash", nil), items];
  else if ([kind isEqual:@"delete"])
    text = [NSString stringWithFormat:NSLocalizedString(@"Deleting %@", nil), items];
  else
    return;
  FVProgressRow *row = AUTORELEASE ([[FVProgressRow alloc] init]);
  row->operation = RETAIN (operation);
  row->owner = owner;
  row->view = [[NSView alloc] initWithFrame:NSMakeRect (0, 0, FVProgressWidth,
                                                         FVProgressRowHeight)];
  CGFloat inner = FVProgressWidth - 2 * FVMargin;
  CGFloat top = FVTopMargin;
  row->title = FVPanelLabel (FVRectFromTop (FVProgressRowHeight, FVMargin, top, inner,
                                            FVFieldHeight),
                             text,
                             [NSFont boldSystemFontOfSize:[NSFont systemFontSize]]);
  [row->view addSubview:row->title];
  row->bar = AUTORELEASE ([[NSProgressIndicator alloc]
      initWithFrame:FVRectFromTop (FVProgressRowHeight, FVMargin,
                                   top + FVFieldHeight + FVLabelGap + 2,
                                   inner - FVButtonMinWidth - FVButtonGap, 16)]);
  [row->bar setIndeterminate:YES];
  [row->bar setMinValue:0];
  [row->bar setMaxValue:1];
  [row->view addSubview:row->bar];
  row->stop = AUTORELEASE ([[NSButton alloc]
      initWithFrame:FVRectFromTop (FVProgressRowHeight,
                                   FVProgressWidth - FVMargin - FVButtonMinWidth,
                                   top + FVFieldHeight + FVLabelGap,
                                   FVButtonMinWidth, FVButtonHeight)]);
  [row->stop setTitle:NSLocalizedString(@"Stop", nil)];
  [row->stop setTarget:owner];
  [row->stop setAction:@selector (stopOperation:)];
  [row->view addSubview:row->stop];
  row->detail = FVPanelLabel (FVRectFromTop (FVProgressRowHeight, FVMargin,
                                             top + FVFieldHeight + FVLabelGap
                                             + FVButtonHeight + FVLabelGap,
                                             inner, 20),
                              NSLocalizedString(@"Preparing…", nil),
                              [NSFont systemFontOfSize:[NSFont smallSystemFontSize]]);
  [row->view addSubview:row->detail];
  [rows addObject:row];
  NSTimer *timer = [NSTimer timerWithTimeInterval:FVProgressDelay
                                           target:self
                                         selector:@selector (showRow:)
                                         userInfo:operation
                                          repeats:NO];
  /* Also while a conflict panel runs modally. */
  [[NSRunLoop currentRunLoop] addTimer:timer forMode:NSDefaultRunLoopMode];
  [[NSRunLoop currentRunLoop] addTimer:timer forMode:NSModalPanelRunLoopMode];
}

- (void)showRow:(NSTimer *)timer
{
  FVProgressRow *row = [self rowForOperation:[timer userInfo]];
  if (!row || row->shown)
    return;
  row->shown = YES;
  [row->bar startAnimation:nil];
  [self layout];
}

- (void)updateOperation:(id)operation progress:(NSDictionary *)progress
{
  FVProgressRow *row = [self rowForOperation:operation];
  if (!row || ![[row->stop title] isEqual:NSLocalizedString (@"Stop", nil)])
    return;
  unsigned long long done = [[progress objectForKey:@"bytesDone"] unsignedLongLongValue];
  unsigned long long total = [[progress objectForKey:@"bytesTotal"] unsignedLongLongValue];
  NSUInteger index = [[progress objectForKey:@"index"] unsignedIntegerValue];
  NSUInteger count = [[progress objectForKey:@"count"] unsignedIntegerValue];
  NSString *name = [progress objectForKey:@"name"];
  if ([[progress objectForKey:@"preparing"] boolValue])
    {
      [row->detail setStringValue:NSLocalizedString(@"Preparing…", nil)];
      return;
    }
  unsigned long long entries = [[progress objectForKey:@"entriesDone"] unsignedLongLongValue];
  unsigned long long entriesTotal = [[progress objectForKey:@"entriesTotal"] unsignedLongLongValue];
  /* Each file costs about as much as 4 KB of data, so a folder of many
     small files still moves the bar. */
  double fraction = total || entriesTotal
      ? (done + 4096.0 * entries) / (total + 4096.0 * entriesTotal)
      : (count ? (double)index / count : 0);
  if ([row->bar isIndeterminate])
    {
      [row->bar stopAnimation:nil];
      [row->bar setIndeterminate:NO];
    }
  [row->bar setDoubleValue:MIN (1, fraction)];
  NSString *position = total
      ? [NSString stringWithFormat:NSLocalizedString(@"%@ of %@", nil), FVSizeString (done), FVSizeString (total)]
      : entriesTotal > count
      ? [NSString stringWithFormat:NSLocalizedString(@"%@ of %@ items", nil), FVCountString (MIN (entries + 1, entriesTotal)),
                                   FVCountString (entriesTotal)]
      : [NSString stringWithFormat:NSLocalizedString(@"%lu of %lu", nil), (unsigned long)MIN (index + 1, count),
                                   (unsigned long)count];
  [row->detail setStringValue:[name length]
      ? [NSString stringWithFormat:@"%@ — %@", name, position] : position];
  if (row->shown)
    [[panel contentView] setNeedsDisplay:YES];
}

- (void)operationStopping:(id)operation
{
  FVProgressRow *row = [self rowForOperation:operation];
  if (!row)
    return;
  [row->stop setTitle:NSLocalizedString(@"Stopping…", nil)];
  [row->stop setEnabled:NO];
  [row->detail setStringValue:NSLocalizedString(@"Stopping. Items already finished stay where they are.", nil)];
}

- (void)endOperation:(id)operation
{
  FVProgressRow *row = [self rowForOperation:operation];
  if (!row)
    return;
  [row->view removeFromSuperview];
  [rows removeObjectIdenticalTo:row];
  [self layout];
}

- (void)dealloc
{
  RELEASE (panel);
  RELEASE (rows);
  DEALLOC;
}

@end

NSString *
FVDateString (NSDate *date)
{
  static NSDateFormatter *formatter = nil;
  if (!date)
    return NSLocalizedString(@"Unknown date", nil);
  if (!formatter)
    {
      formatter = [[NSDateFormatter alloc] init];
      [formatter setFormatterBehavior:NSDateFormatterBehavior10_4];
      [formatter setDateStyle:NSDateFormatterMediumStyle];
      [formatter setTimeStyle:NSDateFormatterShortStyle];
    }
  return [formatter stringFromDate:date];
}

/* "Folder, 12 items", "Text document, 3.4 KB" */
static NSString *
FVConflictDescription (NSString *path, NSDictionary *attributes)
{
  NSString *type = [attributes fileType];
  if ([type isEqual:NSFileTypeDirectory])
    {
      NSUInteger count = [[[NSFileManager defaultManager] contentsOfDirectoryAtPath:path
                                                                              error:NULL] count];
      return [NSString stringWithFormat:count == 1 ? NSLocalizedString(@"Folder, %lu item", nil) : NSLocalizedString(@"Folder, %lu items", nil),
                                        (unsigned long)count];
    }
  if ([type isEqual:NSFileTypeSymbolicLink])
    return NSLocalizedString(@"Symbolic link", nil);
  NSString *extension = [path pathExtension];
  NSString *kind = [extension length]
      ? [NSString stringWithFormat:NSLocalizedString(@"%@ file", nil), [extension uppercaseString]] : NSLocalizedString(@"File", nil);
  return [NSString stringWithFormat:@"%@, %@", kind, FVSizeString ([attributes fileSize])];
}

/* The conflict panel, from the top: the heading (two lines), the question,
   the two items side by side, the note, Apply to all, then the buttons. */
static const CGFloat FVConflictWidth = 560;
static const CGFloat FVConflictColumn = (560 - 2 * FVMargin - FVStackGap) / 2;
static const CGFloat FVConflictItemsTop = FVTopMargin + 44 + FVLabelGap + FVFieldHeight
                                          + FVGroupGap;
static const CGFloat FVConflictHeight = FVTopMargin + 44 + FVLabelGap + FVFieldHeight
                                        + FVGroupGap + 18 + FVLabelGap + 56 + FVGroupGap
                                        + 36 + FVStackGap + FVCheckHeight + FVGroupGap
                                        + FVButtonHeight + FVBottomMargin;

@implementation FVConflictPanel

/* One side of the comparison: a caption, the icon, then name, kind and size,
   and the modified date, marked when it is the newer of the two. */
- (void)addItem:(NSString *)path
        caption:(NSString *)caption
     attributes:(NSDictionary *)attributes
          newer:(BOOL)newer
              x:(CGFloat)x
{
  NSView *content = [panel contentView];
  NSColor *color = FVDialogTextColor (panel);
  CGFloat width = FVConflictColumn;
  CGFloat top = FVConflictItemsTop;
  NSFont *small = [NSFont systemFontOfSize:[NSFont smallSystemFontSize]];
  NSTextField *label = FVPanelLabel (FVRectFromTop (FVConflictHeight, x, top, width, 18),
                                     newer ? [caption stringByAppendingString:NSLocalizedString(@" — newer", nil)] : caption,
                                     small);
  [label setTextColor:color];
  [content addSubview:label];
  top += 18 + FVLabelGap;
  NSImageView *icon = AUTORELEASE ([[NSImageView alloc]
      initWithFrame:FVRectFromTop (FVConflictHeight, x, top, 56, 56)]);
  [icon setImage:[[NSWorkspace sharedWorkspace] iconForFile:path]];
  [icon setImageScaling:NSImageScaleProportionallyUpOrDown];
  [icon setEditable:NO];
  [content addSubview:icon];
  CGFloat textX = x + 56 + FVLabelGap, textWidth = width - 56 - FVLabelGap;
  NSTextField *name = FVPanelLabel (FVRectFromTop (FVConflictHeight, textX, top, textWidth, 20),
                                    [path lastPathComponent],
                                    [NSFont boldSystemFontOfSize:[NSFont systemFontSize]]);
  [name setTextColor:color];
  [name setToolTip:path];
  [content addSubview:name];
  NSTextField *kind = FVPanelLabel (FVRectFromTop (FVConflictHeight, textX, top + 20,
                                                   textWidth, 18),
                                    attributes ? FVConflictDescription (path, attributes)
                                               : NSLocalizedString(@"Unavailable", nil),
                                    small);
  [kind setTextColor:color];
  [content addSubview:kind];
  NSString *modified = [NSString stringWithFormat:NSLocalizedString(@"Modified %@", nil),
                                                  FVDateString ([attributes fileModificationDate])];
  NSTextField *date = FVPanelLabel (FVRectFromTop (FVConflictHeight, textX, top + 38,
                                                   textWidth, 18),
                                    modified, small);
  [date setTextColor:color];
  [date setToolTip:modified];
  [content addSubview:date];
}

- (id)initWithSource:(NSString *)source
         destination:(NSString *)destination
                kind:(NSString *)kind
           remaining:(NSUInteger)remaining
{
  if (!(self = [super init]))
    return nil;
  BOOL move = [kind isEqual:@"move"];
  panel = [[FVDialogPanel alloc] initWithContentRect:NSMakeRect (0, 0, FVConflictWidth,
                                                                FVConflictHeight)
                                           styleMask:NSTitledWindowMask
                                             backing:NSBackingStoreBuffered
                                               defer:NO];
  [panel setTitle:move ? NSLocalizedString(@"Move", nil) : NSLocalizedString(@"Copy", nil)];
  NSView *content = [panel contentView];
  NSColor *color = FVDialogTextColor (panel);
  NSString *folder = [[destination stringByDeletingLastPathComponent] lastPathComponent];
  NSTextField *heading = FVPanelLabel (
      FVRectFromTop (FVConflictHeight, FVMargin, FVTopMargin,
                     FVConflictWidth - 2 * FVMargin, 44),
      [NSString stringWithFormat:NSLocalizedString(@"An item named “%@” already exists in “%@”.", nil),
                                 [destination lastPathComponent], folder],
      [NSFont boldSystemFontOfSize:15]);
  [[heading cell] setWraps:YES];
  [[heading cell] setLineBreakMode:NSLineBreakByWordWrapping];
  [heading setTextColor:color];
  [content addSubview:heading];
  NSTextField *question = FVPanelLabel (
      FVRectFromTop (FVConflictHeight, FVMargin, FVTopMargin + 44 + FVLabelGap,
                     FVConflictWidth - 2 * FVMargin, FVFieldHeight),
      [NSString stringWithFormat:NSLocalizedString(@"Do you want to replace it with the one you’re %@?", nil),
                                 move ? NSLocalizedString(@"moving", nil) : NSLocalizedString(@"copying", nil)],
      [NSFont systemFontOfSize:[NSFont systemFontSize]]);
  [question setTextColor:color];
  [content addSubview:question];
  NSFileManager *fm = [NSFileManager defaultManager];
  NSDictionary *existing = [fm attributesOfItemAtPath:destination error:NULL];
  NSDictionary *incoming = [fm attributesOfItemAtPath:source error:NULL];
  NSComparisonResult order = existing && incoming
      ? [[existing fileModificationDate] compare:[incoming fileModificationDate]]
      : NSOrderedSame;
  [self addItem:destination
         caption:NSLocalizedString(@"Existing item", nil)
      attributes:existing
           newer:order == NSOrderedDescending
               x:FVMargin];
  [self addItem:source
         caption:move ? NSLocalizedString(@"Item you’re moving", nil) : NSLocalizedString(@"Item you’re copying", nil)
      attributes:incoming
           newer:order == NSOrderedAscending
               x:FVMargin + FVConflictColumn + FVStackGap];
  NSTextField *note = FVPanelLabel (
      FVRectFromTop (FVConflictHeight, FVMargin,
                     FVConflictItemsTop + 18 + FVLabelGap + 56 + FVGroupGap,
                     FVConflictWidth - 2 * FVMargin, 36),
      NSLocalizedString(@"Replace keeps the old item beside the new one, named “Workspace replaced item…”. "
      @"Folders are replaced, not merged.", nil),
      [NSFont systemFontOfSize:[NSFont smallSystemFontSize]]);
  [[note cell] setWraps:YES];
  [[note cell] setLineBreakMode:NSLineBreakByWordWrapping];
  [note setTextColor:color];
  [content addSubview:note];
  applyToAll = [[NSButton alloc]
      initWithFrame:NSMakeRect (FVMargin, FVBottomMargin + FVButtonHeight + FVGroupGap,
                                260, FVCheckHeight)];
  [applyToAll setButtonType:NSSwitchButton];
  [applyToAll setTitle:[NSString stringWithFormat:NSLocalizedString(@"Apply to all (%lu more %@)", nil),
                                                  (unsigned long)remaining,
                                                  remaining == 1 ? NSLocalizedString(@"item", nil) : NSLocalizedString(@"items", nil)]];
  if (remaining)
    [content addSubview:applyToAll];
  /* Stop on the left; Skip, Replace and Keep Both, the default, at the
     right. */
  NSArray *titles = [NSArray arrayWithObjects:NSLocalizedString(@"Keep Both", nil), NSLocalizedString(@"Skip", nil), NSLocalizedString(@"Replace", nil), NSLocalizedString(@"Stop", nil), nil];
  CGFloat right = FVConflictWidth - FVMargin - FVButtonMinWidth;
  CGFloat xs[] = { right, right - 2 * (FVButtonMinWidth + FVButtonGap),
                   right - (FVButtonMinWidth + FVButtonGap), FVMargin };
  NSUInteger i;
  for (i = 0; i < [titles count]; i++)
    {
      NSButton *button = AUTORELEASE ([[NSButton alloc]
          initWithFrame:NSMakeRect (xs[i], FVBottomMargin, FVButtonMinWidth,
                                    FVButtonHeight)]);
      [button setTitle:[titles objectAtIndex:i]];
      [button setTag:i];
      [button setTarget:self];
      [button setAction:@selector (choose:)];
      if (i == 0)
        [button setKeyEquivalent:@"\r"];
      else if (i == 3)
        [button setKeyEquivalent:@"\e"];
      [content addSubview:button];
    }
  return self;
}

- (void)choose:(id)sender
{
  [NSApp stopModalWithCode:[sender tag]];
}

- (NSInteger)run
{
  [panel center];
  [panel makeKeyAndOrderFront:nil];
  return FVRunModalPanel (panel);
}

- (BOOL)applyToAll
{
  return [applyToAll superview] && [applyToAll state] == NSOnState;
}

- (NSPanel *)panel
{
  return panel;
}

- (void)dealloc
{
  RELEASE (panel);
  RELEASE (applyToAll);
  DEALLOC;
}

@end

/* A list row: a 24-point icon (the cell's represented object), then the name. */
@interface FVIconTextCell : NSTextFieldCell
@end

@implementation FVIconTextCell

- (void)drawWithFrame:(NSRect)frame inView:(NSView *)view
{
  NSImage *image = [self representedObject];
  NSRect text = frame;
  text.origin.x += 32;
  text.size.width -= 32;
  text.origin.y += (frame.size.height - [[self font] boundingRectForFont].size.height) / 2;
  [super drawWithFrame:text inView:view];
  if (![image isKindOfClass:[NSImage class]])
    return;
  NSSize size = [image size];
  CGFloat scale = size.width > 0 && size.height > 0 ? MIN (24 / size.width, 24 / size.height) : 1;
  [image drawInRect:NSMakeRect (frame.origin.x + 4 + (24 - size.width * scale) / 2,
                               frame.origin.y + (frame.size.height - size.height * scale) / 2,
                               size.width * scale, size.height * scale)
            fromRect:NSZeroRect
           operation:NSCompositeSourceOver
            fraction:1
      respectFlipped:YES
               hints:nil];
}

@end

@implementation FVAppChooser

static NSString *
FVApplicationName (NSString *application)
{
  return [[application lastPathComponent] stringByDeletingPathExtension];
}

- (void)addHeading:(NSString *)title
{
  [rows addObject:[NSDictionary dictionaryWithObject:title forKey:@"heading"]];
}

- (void)addApplication:(NSString *)application
{
  NSImage *image = [[NSWorkspace sharedWorkspace] iconForFile:application];
  [rows addObject:[NSDictionary dictionaryWithObjectsAndKeys:application, @"path",
                                FVApplicationName (application), @"name", image, @"icon", nil]];
}

- (void)loadApplications:(NSArray *)recommended
{
  [rows removeAllObjects];
  NSArray *all = [FVLauncher allApplications];
  NSMutableArray *others = [NSMutableArray array];
  NSUInteger i;
  for (i = 0; i < [all count]; i++)
    if (![recommended containsObject:[all objectAtIndex:i]])
      [others addObject:[all objectAtIndex:i]];
  if ([recommended count])
    {
      [self addHeading:NSLocalizedString(@"Recommended", nil)];
      for (i = 0; i < [recommended count]; i++)
        [self addApplication:[recommended objectAtIndex:i]];
    }
  if ([others count])
    {
      [self addHeading:[recommended count] ? NSLocalizedString(@"Other Applications", nil) : NSLocalizedString(@"All Applications", nil)];
      for (i = 0; i < [others count]; i++)
        [self addApplication:[others objectAtIndex:i]];
    }
  [table reloadData];
}

- (void)updateSaved
{
  NSString *saved = [FVLauncher defaultApplicationForFile:file];
  NSString *extension = [[file pathExtension] lowercaseString];
  [savedLabel setStringValue:saved
      ? [NSString stringWithFormat:NSLocalizedString(@".%@ files always open with %@.", nil), extension,
                                   FVApplicationName (saved)]
      : ([extension length] ? [NSString stringWithFormat:NSLocalizedString(@"No application is saved for .%@ files.", nil),
                                                         extension]
                            : NSLocalizedString(@"A file without an extension can’t have a saved application.", nil))];
  [resetButton setHidden:saved == nil];
}

/* The Open With panel, from the top: the heading (two lines), the list,
   Other…, Always open, the saved application with Reset, then Cancel and
   Open; the list takes what the rest leaves. */
static const CGFloat FVOpenWithWidth = 460, FVOpenWithHeight = 500;
static const CGFloat FVOpenWithBelowList = FVStackGap + FVButtonHeight + FVStackGap
                                           + FVCheckHeight + FVStackGap + FVButtonHeight
                                           + FVGroupGap + FVButtonHeight + FVBottomMargin;

- (id)initWithApplications:(NSArray *)recommended file:(NSString *)path
{
  if (!(self = [super init]))
    return nil;
  file = [path copy];
  rows = [[NSMutableArray alloc] init];
  panel = [[FVDialogPanel alloc] initWithContentRect:NSMakeRect (0, 0, FVOpenWithWidth,
                                                                FVOpenWithHeight)
                                           styleMask:NSTitledWindowMask
                                             backing:NSBackingStoreBuffered
                                               defer:NO];
  [panel setTitle:NSLocalizedString(@"Open With", nil)];
  [panel setDelegate:(id)self];
  NSView *content = [panel contentView];
  NSColor *color = FVDialogTextColor (panel);
  NSTextField *heading = FVPanelLabel (
      FVRectFromTop (FVOpenWithHeight, FVMargin, FVTopMargin, FVOpenWithWidth - 2 * FVMargin,
                     40),
      [NSString stringWithFormat:NSLocalizedString(@"Choose an application to open “%@”.", nil), [path lastPathComponent]],
      [NSFont boldSystemFontOfSize:15]);
  [[heading cell] setWraps:YES];
  [[heading cell] setLineBreakMode:NSLineBreakByWordWrapping];
  [heading setTextColor:color];
  [content addSubview:heading];
  NSScrollView *scroll = AUTORELEASE ([[NSScrollView alloc]
      initWithFrame:NSMakeRect (FVMargin, FVOpenWithBelowList, FVOpenWithWidth - 2 * FVMargin,
                                FVOpenWithHeight - FVTopMargin - 40 - FVLabelGap
                                - FVOpenWithBelowList)]);
  [scroll setHasVerticalScroller:YES];
  [scroll setBorderType:NSBezelBorder];
  table = [[NSTableView alloc] initWithFrame:[[scroll contentView] bounds]];
  NSTableColumn *column = AUTORELEASE ([[NSTableColumn alloc] initWithIdentifier:@"name"]);
  [column setWidth:NSWidth ([[scroll contentView] bounds])];
  [column setEditable:NO];
  FVIconTextCell *cell = AUTORELEASE ([[FVIconTextCell alloc] initTextCell:@""]);
  [cell setEditable:NO];
  [cell setSelectable:NO];
  [column setDataCell:cell];
  [table addTableColumn:column];
  [table setHeaderView:nil];
  [table setRowHeight:28];
  [table setGridStyleMask:NSTableViewGridNone];
  [table setAllowsEmptySelection:YES];
  [table setDataSource:(id)self];
  [table setDelegate:(id)self];
  [table setTarget:self];
  [table setDoubleAction:@selector (openSelected:)];
  [scroll setDocumentView:table];
  [content addSubview:scroll];
  CGFloat y = FVOpenWithBelowList - FVStackGap - FVButtonHeight; /* the row's bottom */
  NSButton *other = AUTORELEASE ([[NSButton alloc]
      initWithFrame:NSMakeRect (FVMargin, y, 110, FVButtonHeight)]);
  [other setTitle:NSLocalizedString(@"Other…", nil)];
  [other setTarget:self];
  [other setAction:@selector (browse:)];
  [other setToolTip:NSLocalizedString(@"Choose an application bundle that isn’t listed", nil)];
  [content addSubview:other];
  NSString *extension = [[path pathExtension] lowercaseString];
  y -= FVStackGap + FVCheckHeight;
  always = [[NSButton alloc]
      initWithFrame:NSMakeRect (FVMargin, y, FVOpenWithWidth - 2 * FVMargin, FVCheckHeight)];
  [always setButtonType:NSSwitchButton];
  [always setTitle:[extension length]
      ? [NSString stringWithFormat:NSLocalizedString(@"Always open .%@ files with this application", nil), extension]
      : NSLocalizedString(@"Always open with this application", nil)];
  [always setEnabled:[extension length] > 0];
  [content addSubview:always];
  y -= FVStackGap + FVButtonHeight;
  CGFloat right = FVOpenWithWidth - FVMargin - FVButtonMinWidth;
  savedLabel = RETAIN (FVPanelLabel (NSMakeRect (FVMargin, y, right - FVButtonGap - FVMargin,
                                                 20),
                                     @"",
                                     [NSFont systemFontOfSize:[NSFont smallSystemFontSize]]));
  [savedLabel setTextColor:color];
  [content addSubview:savedLabel];
  resetButton = [[NSButton alloc]
      initWithFrame:NSMakeRect (right, y, FVButtonMinWidth, FVButtonHeight)];
  [resetButton setTitle:NSLocalizedString(@"Reset", nil)];
  [resetButton setTarget:self];
  [resetButton setAction:@selector (reset:)];
  [resetButton setToolTip:NSLocalizedString(@"Forget the saved application; Workspace will ask again", nil)];
  [content addSubview:resetButton];
  NSButton *cancel = AUTORELEASE ([[NSButton alloc]
      initWithFrame:NSMakeRect (right - FVButtonGap - FVButtonMinWidth, FVBottomMargin,
                                FVButtonMinWidth, FVButtonHeight)]);
  [cancel setTitle:NSLocalizedString(@"Cancel", nil)];
  [cancel setTag:1];
  [cancel setKeyEquivalent:@"\e"];
  [cancel setTarget:self];
  [cancel setAction:@selector (choose:)];
  [content addSubview:cancel];
  openButton = [[NSButton alloc]
      initWithFrame:NSMakeRect (right, FVBottomMargin, FVButtonMinWidth, FVButtonHeight)];
  [openButton setTitle:NSLocalizedString(@"Open", nil)];
  [openButton setTag:0];
  [openButton setKeyEquivalent:@"\r"];
  [openButton setTarget:self];
  [openButton setAction:@selector (choose:)];
  [content addSubview:openButton];
  [self loadApplications:recommended];
  [self updateSaved];
  /* Select the saved or best application. */
  NSString *saved = [FVLauncher defaultApplicationForFile:path];
  [table deselectAll:nil];
  if (!(saved && [self selectApplication:saved]) && [recommended count])
    [self selectApplication:[recommended objectAtIndex:0]];
  [openButton setEnabled:[self selectedApplication] != nil];
  return self;
}

- (NSInteger)numberOfRowsInTableView:(NSTableView *)sender
{
  return [rows count];
}

- (id)tableView:(NSTableView *)sender
    objectValueForTableColumn:(NSTableColumn *)column
                          row:(NSInteger)row
{
  NSDictionary *entry = [rows objectAtIndex:row];
  return [entry objectForKey:@"heading"] ? [entry objectForKey:@"heading"]
                                         : [entry objectForKey:@"name"];
}

- (void)tableView:(NSTableView *)sender
    willDisplayCell:(id)cell
     forTableColumn:(NSTableColumn *)column
                row:(NSInteger)row
{
  NSDictionary *entry = [rows objectAtIndex:row];
  BOOL heading = [entry objectForKey:@"heading"] != nil;
  [cell setRepresentedObject:[entry objectForKey:@"icon"]];
  [cell setFont:heading ? [NSFont boldSystemFontOfSize:[NSFont smallSystemFontSize]]
                        : [NSFont systemFontOfSize:[NSFont systemFontSize]]];
}

- (BOOL)tableView:(NSTableView *)sender shouldSelectRow:(NSInteger)row
{
  return [[rows objectAtIndex:row] objectForKey:@"path"] != nil;
}

- (void)tableViewSelectionDidChange:(NSNotification *)note
{
  [openButton setEnabled:[self selectedApplication] != nil];
}

- (NSString *)selectedApplication
{
  NSInteger row = [table selectedRow];
  return row >= 0 && row < (NSInteger)[rows count] ? [[rows objectAtIndex:row] objectForKey:@"path"]
                                                   : nil;
}

- (BOOL)selectApplication:(NSString *)application
{
  NSUInteger i;
  for (i = 0; i < [rows count]; i++)
    if ([[[rows objectAtIndex:i] objectForKey:@"path"] isEqual:application])
      {
        [table selectRowIndexes:[NSIndexSet indexSetWithIndex:i] byExtendingSelection:NO];
        [table scrollRowToVisible:i];
        [openButton setEnabled:YES];
        return YES;
      }
  return NO;
}

- (void)browse:(id)sender
{
  NSOpenPanel *picker = [NSOpenPanel openPanel];
  [picker setTitle:NSLocalizedString(@"Choose an Application", nil)];
  [picker setCanChooseDirectories:YES];
  [picker setCanChooseFiles:YES];
  [picker setAllowsMultipleSelection:NO];
  NSArray *directories = NSSearchPathForDirectoriesInDomains (NSApplicationDirectory,
                                                              NSAllDomainsMask, YES);
  if ([picker runModalForDirectory:[directories count] ? [directories objectAtIndex:0] : nil
                              file:nil
                             types:[NSArray arrayWithObject:@"app"]] != NSOKButton)
    return;
  NSString *app = [picker filename];
  if (![[NSWorkspace sharedWorkspace] locateApplicationBinary:app])
    return;
  if (![self selectApplication:app])
    {
      [rows insertObject:[NSDictionary dictionaryWithObject:NSLocalizedString(@"Chosen", nil) forKey:@"heading"] atIndex:0];
      NSDictionary *entry;
      [self addApplication:app];
      entry = RETAIN ([rows lastObject]);
      [rows removeLastObject];
      [rows insertObject:entry atIndex:1];
      RELEASE (entry);
      [table reloadData];
      [self selectApplication:app];
    }
}

- (void)reset:(id)sender
{
  [FVLauncher setDefaultApplication:nil forFile:file];
  [always setState:NSOffState];
  [self updateSaved];
}

- (void)openSelected:(id)sender
{
  if ([self selectedApplication])
    [NSApp stopModalWithCode:0];
}

- (void)choose:(id)sender
{
  [NSApp stopModalWithCode:[sender tag]];
}

- (NSInteger)run
{
  [panel center];
  [panel makeKeyAndOrderFront:nil];
  [panel makeFirstResponder:table];
  return FVRunModalPanel (panel);
}

- (BOOL)apply
{
  return [always isEnabled] && [always state] == NSOnState;
}

- (NSPanel *)panel
{
  return panel;
}

- (void)dealloc
{
  [panel setDelegate:nil];
  [table setDataSource:nil];
  [table setDelegate:nil];
  RELEASE (panel);
  RELEASE (file);
  RELEASE (table);
  RELEASE (rows);
  RELEASE (always);
  RELEASE (openButton);
  RELEASE (savedLabel);
  RELEASE (resetButton);
  DEALLOC;
}

@end
