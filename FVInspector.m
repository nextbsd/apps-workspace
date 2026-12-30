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

#import "FVInspector.h"
#import "FVWindow.h"
#import "FVOperations.h"
#import "FVPanels.h"
#import "FVMetrics.h"
#include <sys/stat.h>
#include <pwd.h>
#include <grp.h>
#include <unistd.h>

/* Counts the total size of some paths off the main thread. */
@interface FVSizeJob : NSObject
{
@public
  NSArray *paths;
  id target;
  NSUInteger generation;
  volatile BOOL stop;
}
@end

@implementation FVSizeJob

- (void)run
{
  CREATE_AUTORELEASE_POOL (pool);
  unsigned long long total = 0, entries = 0;
  NSUInteger i;
  for (i = 0; i < [paths count] && !stop; i++)
    {
      unsigned long long count = 0;
      total += FVTreeSize ([paths objectAtIndex:i], &count, &stop);
      entries += count;
    }
  if (!stop)
    [target performSelectorOnMainThread:@selector (sizeComputed:)
                             withObject:[NSDictionary dictionaryWithObjectsAndKeys:
                                 [NSNumber numberWithUnsignedLongLong:total], @"total",
                                 [NSNumber numberWithUnsignedLongLong:entries], @"entries",
                                 [NSNumber numberWithUnsignedInteger:generation], @"generation",
                                 nil]
                          waitUntilDone:NO];
  RELEASE (pool);
}

- (void)dealloc
{
  RELEASE (paths);
  RELEASE (target);
  DEALLOC;
}

@end

static NSString *
FVUserName (uid_t uid)
{
  struct passwd *entry = getpwuid (uid);
  return entry ? [NSString stringWithUTF8String:entry->pw_name]
               : [NSString stringWithFormat:@"%lu", (unsigned long)uid];
}

static NSString *
FVGroupName (gid_t gid)
{
  struct group *entry = getgrgid (gid);
  return entry ? [NSString stringWithUTF8String:entry->gr_name]
               : [NSString stringWithFormat:@"%lu", (unsigned long)gid];
}

static NSTextField *
FVInspectorLabel (NSView *view, NSRect frame, NSString *text, BOOL bold)
{
  NSTextField *field = AUTORELEASE ([[NSTextField alloc] initWithFrame:frame]);
  [field setEditable:NO];
  [field setSelectable:NO];
  [field setBezeled:NO];
  [field setBordered:NO];
  [field setDrawsBackground:NO];
  [field setFont:bold ? [NSFont boldSystemFontOfSize:[NSFont smallSystemFontSize]]
                      : [NSFont systemFontOfSize:[NSFont smallSystemFontSize]]];
  [[field cell] setLineBreakMode:NSLineBreakByTruncatingMiddle];
  [field setStringValue:text];
  [view addSubview:field];
  return field;
}

/* Laid out from the top (nextbsd/nextbsd#871): the icon, five lines,
   ownership, the permissions grid, its note, then Revert and Apply 20
   from the bottom; the height is what that takes. */
static const CGFloat FVInspectorWidth = 380, FVInspectorHeight = 540;
/* The lines of small print: Size, Location and so on. */
static const CGFloat FVInspectorLine = 24;

/* A frame given by its distance from the panel's top. */
static NSRect
FVInspectorRect (CGFloat x, CGFloat top, CGFloat width, CGFloat height)
{
  return NSMakeRect (x, FVInspectorHeight - top - height, width, height);
}

@implementation FVInspector

+ (FVInspector *)sharedInspector
{
  static FVInspector *shared = nil;
  if (!shared)
    shared = [[FVInspector alloc] init];
  return shared;
}

- (NSPanel *)panel
{
  return panel;
}

- (NSArray *)paths
{
  return paths;
}

- (void)buildPanel
{
  panel = [[NSPanel alloc]
      initWithContentRect:NSMakeRect (0, 0, FVInspectorWidth, FVInspectorHeight)
                styleMask:NSTitledWindowMask | NSClosableWindowMask
                  backing:NSBackingStoreBuffered
                    defer:NO];
  [panel setTitle:NSLocalizedString(@"Inspector", nil)];
  [panel setReleasedWhenClosed:NO];
  [panel setHidesOnDeactivate:NO];
  [panel setFloatingPanel:YES];
  NSView *content = [panel contentView];
  NSColor *color = FVDialogTextColor (panel);
  /* Laid out from the top down: "top" is a distance from the top. */
  CGFloat top = FVTopMargin;
  CGFloat labelX = FVMargin, labelWidth = 72;
  CGFloat valueX = labelX + labelWidth + FVLabelGap;
  CGFloat valueWidth = FVInspectorWidth - FVMargin - valueX;
  icon = [[NSImageView alloc] initWithFrame:FVInspectorRect (FVMargin, top, 64, 64)];
  [icon setImageScaling:NSImageScaleProportionallyUpOrDown];
  [icon setEditable:NO];
  [content addSubview:icon];
  /* The name and kind beside the icon, as an alert's title and message. */
  CGFloat textX = FVMargin + 64 + FVBoxInset;
  nameField = [[NSTextField alloc]
      initWithFrame:FVInspectorRect (textX, top, FVInspectorWidth - FVMargin - textX,
                                     FVFieldHeight)];
  [nameField setTarget:self];
  [nameField setAction:@selector (rename:)];
  [nameField setToolTip:NSLocalizedString(@"Type a new name and press Return to rename.", nil)];
  [content addSubview:nameField];
  kindLabel = RETAIN (FVInspectorLabel (content,
      FVInspectorRect (textX + 2, top + FVFieldHeight + FVLabelGap,
                       FVInspectorWidth - FVMargin - textX - 2, 20), @"", NO));
  [kindLabel setTextColor:color];
  top += 64 + FVGroupGap;

  /* One line each, small print. */
  values = [[NSMutableDictionary alloc] init];
  NSArray *rows = [NSArray arrayWithObjects:NSLocalizedString(@"Size", nil), NSLocalizedString(@"Location", nil), NSLocalizedString(@"Created", nil), NSLocalizedString(@"Modified", nil),
                                            NSLocalizedString(@"Link to", nil), nil];
  NSUInteger i;
  for (i = 0; i < [rows count]; i++, top += FVInspectorLine)
    {
      NSString *title = [rows objectAtIndex:i];
      NSTextField *label = FVInspectorLabel (content,
                                             FVInspectorRect (labelX, top, labelWidth, 20),
                                             [title stringByAppendingString:@":"], YES);
      [label setAlignment:NSRightTextAlignment];
      [label setTextColor:color];
      NSTextField *value = FVInspectorLabel (content,
                                             FVInspectorRect (valueX, top, valueWidth, 20),
                                             @"", NO);
      [value setTextColor:color];
      [values setObject:value forKey:title];
      [values setObject:label forKey:[title stringByAppendingString:@" label"]];
    }

  top += 20 - FVInspectorLine + FVGroupGap;
  NSTextField *heading = FVInspectorLabel (content,
                                           FVInspectorRect (FVMargin, top,
                                                            FVInspectorWidth - 2 * FVMargin, 20),
                                           NSLocalizedString(@"Ownership and Permissions", nil), YES);
  [heading setTextColor:color];
  top += 20 + FVLabelGap;
  NSTextField *ownerLabel = FVInspectorLabel (content,
                                              FVInspectorRect (labelX, top + 1, labelWidth, 20),
                                              NSLocalizedString(@"Owner:", nil), YES);
  [ownerLabel setAlignment:NSRightTextAlignment];
  [ownerLabel setTextColor:color];
  ownerPopUp = [[NSPopUpButton alloc]
      initWithFrame:FVInspectorRect (valueX, top, 200, FVFieldHeight) pullsDown:NO];
  [ownerPopUp setTarget:self];
  [ownerPopUp setAction:@selector (changed:)];
  [content addSubview:ownerPopUp];
  top += FVFieldHeight + FVStackGap;
  NSTextField *groupLabel = FVInspectorLabel (content,
                                              FVInspectorRect (labelX, top + 1, labelWidth, 20),
                                              NSLocalizedString(@"Group:", nil), YES);
  [groupLabel setAlignment:NSRightTextAlignment];
  [groupLabel setTextColor:color];
  groupPopUp = [[NSPopUpButton alloc]
      initWithFrame:FVInspectorRect (valueX, top, 200, FVFieldHeight) pullsDown:NO];
  [groupPopUp setTarget:self];
  [groupPopUp setAction:@selector (changed:)];
  [content addSubview:groupPopUp];
  top += FVFieldHeight + FVGroupGap;

  /* Read/Write/Execute for Owner, Group and Others, as NeXTSTEP's grid:
     a checkbox line each. */
  NSArray *columns = [NSArray arrayWithObjects:NSLocalizedString(@"Read", nil), NSLocalizedString(@"Write", nil), NSLocalizedString(@"Execute", nil), nil];
  NSArray *classes = [NSArray arrayWithObjects:NSLocalizedString(@"Owner", nil), NSLocalizedString(@"Group", nil), NSLocalizedString(@"Others", nil), nil];
  for (i = 0; i < [columns count]; i++)
    {
      NSTextField *label = FVInspectorLabel (content,
                                             FVInspectorRect (valueX + i * 80, top, 76, 20),
                                             [columns objectAtIndex:i], YES);
      [label setTextColor:color];
    }
  top += 22;
  permissionBoxes = [[NSMutableArray alloc] init];
  NSUInteger row;
  for (row = 0; row < [classes count]; row++, top += FVCheckSpacing)
    {
      NSTextField *label = FVInspectorLabel (content,
                                             FVInspectorRect (labelX, top, labelWidth, 20),
                                             [classes objectAtIndex:row], YES);
      [label setAlignment:NSRightTextAlignment];
      [label setTextColor:color];
      for (i = 0; i < [columns count]; i++)
        {
          NSButton *box = AUTORELEASE ([[NSButton alloc]
              initWithFrame:FVInspectorRect (valueX + 6 + i * 80, top + 1,
                                             FVCheckHeight, FVCheckHeight)]);
          [box setButtonType:NSSwitchButton];
          [box setTitle:@""];
          /* Bit for this class and right: owner read is 0400. */
          [box setTag:(4 >> i) << (3 * (2 - row))];
          [box setTarget:self];
          [box setAction:@selector (changed:)];
          [box setToolTip:[NSString stringWithFormat:NSLocalizedString(@"%@ can %@", nil), [classes objectAtIndex:row],
                              [[columns objectAtIndex:i] lowercaseString]]];
          [content addSubview:box];
          [permissionBoxes addObject:box];
        }
    }
  top += 20 - FVCheckSpacing + FVGroupGap;
  permissionNote = RETAIN (FVInspectorLabel (content,
                                             FVInspectorRect (FVMargin, top,
                                                              FVInspectorWidth - 2 * FVMargin,
                                                              34),
                                             @"", NO));
  [[permissionNote cell] setWraps:YES];
  [[permissionNote cell] setLineBreakMode:NSLineBreakByWordWrapping];
  [permissionNote setTextColor:color];
  /* Apply, the default, at the right; Revert to its left. */
  CGFloat buttonX = FVInspectorWidth - FVMargin - FVButtonMinWidth;
  applyButton = [[NSButton alloc]
      initWithFrame:NSMakeRect (buttonX, FVBottomMargin, FVButtonMinWidth, FVButtonHeight)];
  [applyButton setTitle:NSLocalizedString(@"Apply", nil)];
  [applyButton setTarget:self];
  [applyButton setAction:@selector (apply:)];
  revertButton = [[NSButton alloc]
      initWithFrame:NSMakeRect (buttonX - FVButtonGap - FVButtonMinWidth, FVBottomMargin,
                                FVButtonMinWidth, FVButtonHeight)];
  [revertButton setTitle:NSLocalizedString(@"Revert", nil)];
  [revertButton setTarget:self];
  [revertButton setAction:@selector (revert:)];
  [content addSubview:revertButton];
  [content addSubview:applyButton];
  [[NSNotificationCenter defaultCenter] addObserver:self
                                           selector:@selector (panelWillClose:)
                                               name:NSWindowWillCloseNotification
                                             object:panel];
  if (![panel setFrameUsingName:@"Inspector"])
    [panel center];
  [panel setFrameAutosaveName:@"Inspector"];
}

- (void)setValue:(NSString *)text forRow:(NSString *)row
{
  NSTextField *field = [values objectForKey:row];
  BOOL show = text != nil;
  [field setStringValue:show ? text : @""];
  [field setToolTip:show ? text : nil];
  [field setHidden:!show];
  [[values objectForKey:[row stringByAppendingString:@" label"]] setHidden:!show];
}

- (void)stopSizeJob
{
  if (sizeJob)
    ((FVSizeJob *)sizeJob)->stop = YES;
  RELEASE (sizeJob);
  sizeJob = nil;
}

- (void)countSizeOf:(NSArray *)folders
{
  FVSizeJob *job = [[FVSizeJob alloc] init];
  job->paths = [folders copy];
  job->target = RETAIN (self);
  job->generation = generation;
  sizeJob = job;
  [NSThread detachNewThreadSelector:@selector (run) toTarget:job withObject:nil];
}

- (void)sizeComputed:(NSDictionary *)result
{
  if ([[result objectForKey:@"generation"] unsignedIntegerValue] != generation)
    return;
  RELEASE (sizeJob);
  sizeJob = nil;
  unsigned long long total = [[result objectForKey:@"total"] unsignedLongLongValue];
  unsigned long long entries = [[result objectForKey:@"entries"] unsignedLongLongValue];
  /* The count includes each folder itself. */
  if ([paths count] == 1 && entries)
    entries--;
  [self setValue:[paths count] == 1
                     ? [NSString stringWithFormat:NSLocalizedString(@"%@ in %llu %@", nil), FVSizeString (total), entries,
                                                  entries == 1 ? NSLocalizedString(@"item", nil) : NSLocalizedString(@"items", nil)]
                     : [NSString stringWithFormat:NSLocalizedString(@"%@ in all", nil), FVSizeString (total)]
          forRow:NSLocalizedString(@"Size", nil)];
}

/* Fills the owner and group menus. Only root may give an item away; its
   owner may choose among the groups they belong to. */
- (void)loadOwner:(uid_t)uid group:(gid_t)gid editable:(BOOL)editable
{
  BOOL root = getuid () == 0;
  [ownerPopUp removeAllItems];
  [groupPopUp removeAllItems];
  NSMutableArray *owners = [NSMutableArray array], *groups = [NSMutableArray array];
  if (root && editable)
    {
      struct passwd *user;
      setpwent ();
      while ((user = getpwent ()))
        [owners addObject:[NSNumber numberWithUnsignedLong:user->pw_uid]];
      endpwent ();
      struct group *entry;
      setgrent ();
      while ((entry = getgrent ()))
        [groups addObject:[NSNumber numberWithUnsignedLong:entry->gr_gid]];
      endgrent ();
    }
  else if (editable)
    {
      gid_t list[NGROUPS_MAX + 1];
      int count = getgroups (NGROUPS_MAX, list), i;
      for (i = 0; i < count; i++)
        [groups addObject:[NSNumber numberWithUnsignedLong:list[i]]];
      [groups addObject:[NSNumber numberWithUnsignedLong:getegid ()]];
    }
  NSNumber *currentOwner = [NSNumber numberWithUnsignedLong:uid];
  NSNumber *currentGroup = [NSNumber numberWithUnsignedLong:gid];
  if (![owners containsObject:currentOwner])
    [owners addObject:currentOwner];
  if (![groups containsObject:currentGroup])
    [groups addObject:currentGroup];
  NSUInteger i;
  for (i = 0; i < [owners count]; i++)
    {
      NSString *title = FVUserName ([[owners objectAtIndex:i] unsignedLongValue]);
      if ([ownerPopUp indexOfItemWithTitle:title] >= 0)
        continue;
      [ownerPopUp addItemWithTitle:title];
      [[ownerPopUp lastItem] setRepresentedObject:[owners objectAtIndex:i]];
    }
  for (i = 0; i < [groups count]; i++)
    {
      NSString *title = FVGroupName ([[groups objectAtIndex:i] unsignedLongValue]);
      if ([groupPopUp indexOfItemWithTitle:title] >= 0)
        continue;
      [groupPopUp addItemWithTitle:title];
      [[groupPopUp lastItem] setRepresentedObject:[groups objectAtIndex:i]];
    }
  [ownerPopUp selectItemWithTitle:FVUserName (uid)];
  [groupPopUp selectItemWithTitle:FVGroupName (gid)];
  [ownerPopUp setEnabled:root && editable];
  [groupPopUp setEnabled:editable && [groupPopUp numberOfItems] > 1];
}

- (void)setPermissionsEnabled:(BOOL)enabled mode:(mode_t)mode
{
  NSUInteger i;
  for (i = 0; i < [permissionBoxes count]; i++)
    {
      NSButton *box = [permissionBoxes objectAtIndex:i];
      [box setState:(mode & [box tag]) ? NSOnState : NSOffState];
      [box setEnabled:enabled];
    }
}

- (void)reload
{
  generation++;
  [self stopSizeJob];
  NSFileManager *fm = [NSFileManager defaultManager];
  NSUInteger count = [paths count];
  [applyButton setEnabled:NO];
  [revertButton setEnabled:NO];
  if (count == 1)
    {
      NSString *item = [paths objectAtIndex:0];
      FVItem *info = [FVItem itemAtPath:item];
      NSDictionary *attributes = [info attributes];
      struct stat st;
      BOOL exists = lstat ([item fileSystemRepresentation], &st) == 0;
      [icon setImage:[viewer iconForPath:item]];
      [nameField setStringValue:[item lastPathComponent]];
      /* Only a name the user may change: not a disk, a dataset, or an
         item in a folder they can't write. */
      BOOL renamable = exists && FVCanRename (item);
      [nameField setEditable:renamable];
      [nameField setEnabled:renamable];
      [kindLabel setStringValue:[info kind]];
      if ([info directory])
        {
          [self setValue:NSLocalizedString(@"Calculating…", nil) forRow:NSLocalizedString(@"Size", nil)];
          [self countSizeOf:paths];
        }
      else if (exists)
        [self setValue:st.st_size < 1000 ? FVSizeString (st.st_size)
                                         : [NSString stringWithFormat:NSLocalizedString(@"%@ (%llu bytes)", nil),
                                                FVSizeString (st.st_size),
                                                (unsigned long long)st.st_size]
                forRow:NSLocalizedString(@"Size", nil)];
      else
        [self setValue:NSLocalizedString(@"Unavailable", nil) forRow:NSLocalizedString(@"Size", nil)];
      [self setValue:[item stringByDeletingLastPathComponent] forRow:NSLocalizedString(@"Location", nil)];
      [self setValue:[attributes fileCreationDate] ? FVDateString ([attributes fileCreationDate])
                                                   : NSLocalizedString(@"Unknown", nil)
              forRow:NSLocalizedString(@"Created", nil)];
      [self setValue:FVDateString ([attributes fileModificationDate]) forRow:NSLocalizedString(@"Modified", nil)];
      [self setValue:[info link] ? [fm pathContentOfSymbolicLinkAtPath:item] : nil
              forRow:NSLocalizedString(@"Link to", nil)];
      BOOL mayChange = exists && (getuid () == 0 || st.st_uid == getuid ());
      BOOL link = exists && S_ISLNK (st.st_mode);
      [self loadOwner:exists ? st.st_uid : 0 group:exists ? st.st_gid : 0 editable:mayChange];
      [self setPermissionsEnabled:mayChange && !link mode:exists ? st.st_mode : 0];
      if (!exists)
        [permissionNote setStringValue:NSLocalizedString(@"This item is no longer there.", nil)];
      else if (link)
        [permissionNote setStringValue:NSLocalizedString(@"A symbolic link has no permissions of its own; "
                                       @"inspect the item it points to.", nil)];
      else if (!mayChange)
        [permissionNote setStringValue:[NSString stringWithFormat:
            NSLocalizedString(@"Only %@ or an administrator can change these.", nil), FVUserName (st.st_uid)]];
      else
        [permissionNote setStringValue:getuid () == 0
            ? NSLocalizedString(@"Changes apply when you click Apply.", nil)
            : NSLocalizedString(@"Changes apply when you click Apply. Only an administrator can change the owner.", nil)];
      return;
    }
  /* Several items: one combined summary. */
  NSUInteger folders = 0, i;
  NSString *location = nil;
  BOOL sameLocation = YES;
  unsigned long long bytes = 0;
  for (i = 0; i < count; i++)
    {
      NSString *item = [paths objectAtIndex:i];
      FVItem *info = [FVItem itemAtPath:item];
      if ([info directory])
        folders++;
      else
        bytes += [[info attributes] fileSize];
      NSString *parent = [item stringByDeletingLastPathComponent];
      if (!location)
        location = parent;
      else if (![location isEqual:parent])
        sameLocation = NO;
    }
  [icon setImage:[viewer iconForPath:[paths objectAtIndex:0]]];
  [nameField setStringValue:[NSString stringWithFormat:NSLocalizedString(@"%lu items", nil), (unsigned long)count]];
  [nameField setEditable:NO];
  [nameField setEnabled:NO];
  NSUInteger files = count - folders;
  NSMutableArray *kinds = [NSMutableArray array];
  if (folders)
    [kinds addObject:[NSString stringWithFormat:folders == 1 ? NSLocalizedString(@"%lu folder", nil) : NSLocalizedString(@"%lu folders", nil),
                                                (unsigned long)folders]];
  if (files)
    [kinds addObject:[NSString stringWithFormat:files == 1 ? NSLocalizedString(@"%lu file", nil) : NSLocalizedString(@"%lu files", nil),
                                                (unsigned long)files]];
  [kindLabel setStringValue:[kinds componentsJoinedByString:@", "]];
  if (folders)
    {
      [self setValue:NSLocalizedString(@"Calculating…", nil) forRow:NSLocalizedString(@"Size", nil)];
      [self countSizeOf:paths];
    }
  else
    [self setValue:[NSString stringWithFormat:NSLocalizedString(@"%@ in all", nil), FVSizeString (bytes)] forRow:NSLocalizedString(@"Size", nil)];
  [self setValue:sameLocation ? location : NSLocalizedString(@"Several folders", nil) forRow:NSLocalizedString(@"Location", nil)];
  [self setValue:nil forRow:NSLocalizedString(@"Created", nil)];
  [self setValue:nil forRow:NSLocalizedString(@"Modified", nil)];
  [self setValue:nil forRow:NSLocalizedString(@"Link to", nil)];
  [ownerPopUp removeAllItems];
  [groupPopUp removeAllItems];
  [ownerPopUp setEnabled:NO];
  [groupPopUp setEnabled:NO];
  [self setPermissionsEnabled:NO mode:0];
  [permissionNote setStringValue:NSLocalizedString(@"Select one item to see or change its owner and permissions.", nil)];
}

- (void)inspectViewer:(FVWindow *)controller
{
  NSArray *selected = [controller selectedPaths];
  if (![selected count] && ![[controller currentPath] isEqual:FVRecentsLocation])
    selected = [NSArray arrayWithObject:[controller currentPath]];
  if (![selected count])
    return;
  if (viewer == controller && [selected isEqual:paths])
    return;
  viewer = controller;
  ASSIGN (paths, selected);
  [self reload];
}

- (void)showForViewer:(FVWindow *)controller
{
  if (!panel)
    [self buildPanel];
  RELEASE (paths);
  paths = nil;
  [self inspectViewer:controller];
  [panel orderFront:nil];
}

- (void)viewerSelectionChanged:(FVWindow *)controller
{
  if ([panel isVisible])
    [self inspectViewer:controller];
}

- (void)viewerClosed:(FVWindow *)controller
{
  if (viewer == controller)
    viewer = nil;
}

- (void)panelWillClose:(NSNotification *)note
{
  generation++;
  [self stopSizeJob];
}

- (void)changed:(id)sender
{
  [applyButton setEnabled:YES];
  [revertButton setEnabled:YES];
}

- (void)revert:(id)sender
{
  [self reload];
}

- (void)apply:(id)sender
{
  if ([paths count] != 1)
    return;
  mode_t mode = 0;
  NSUInteger i;
  for (i = 0; i < [permissionBoxes count]; i++)
    if ([[permissionBoxes objectAtIndex:i] state] == NSOnState)
      mode |= [[permissionBoxes objectAtIndex:i] tag];
  NSError *error = nil;
  if (![FVOperations setOwner:[[[ownerPopUp selectedItem] representedObject] unsignedLongValue]
                        group:[[[groupPopUp selectedItem] representedObject] unsignedLongValue]
                  permissions:mode
                       ofPath:[paths objectAtIndex:0]
                        error:&error])
    FVRunAlert (NSLocalizedString(@"Inspector", nil), NSLocalizedString(@"The change couldn’t be made.", nil), [error localizedDescription],
                @"OK", nil);
  [self reload];
  [viewer refresh:nil];
}

- (void)rename:(id)sender
{
  if ([paths count] != 1 || !viewer)
    return;
  NSString *name = [nameField stringValue];
  NSString *problem = [viewer renamePath:[paths objectAtIndex:0] toName:name];
  if (problem)
    {
      NSBeep ();
      FVRunAlert (NSLocalizedString(@"Inspector", nil), NSLocalizedString(@"The item couldn’t be renamed.", nil), problem, @"OK", nil);
      [nameField setStringValue:[[paths objectAtIndex:0] lastPathComponent]];
    }
}

- (void)dealloc
{
  [[NSNotificationCenter defaultCenter] removeObserver:self];
  [self stopSizeJob];
  RELEASE (panel);
  RELEASE (paths);
  RELEASE (icon);
  RELEASE (nameField);
  RELEASE (kindLabel);
  RELEASE (values);
  RELEASE (ownerPopUp);
  RELEASE (groupPopUp);
  RELEASE (permissionBoxes);
  RELEASE (permissionNote);
  RELEASE (applyButton);
  RELEASE (revertButton);
  DEALLOC;
}

@end
