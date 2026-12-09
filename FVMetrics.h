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

/*
 * The sizes Workspace's windows are laid out with (nextbsd/nextbsd#871):
 * those the NextBSD theme draws controls at, from its AppearanceMetrics.h
 * (named in each comment), which isn't installed for apps.
 */

#ifndef FV_METRICS_H
#define FV_METRICS_H

#import <Foundation/Foundation.h>

/* A window's content keeps this far from its edges; a tab view, this far
   from the top. */
#define FVMargin 24.0          /* METRICS_CONTENT_SIDE_MARGIN */
#define FVTopMargin 15.0       /* METRICS_CONTENT_TOP_MARGIN */
#define FVTabTopMargin 12.0    /* METRICS_SPACE_12 */
#define FVBottomMargin 20.0    /* METRICS_CONTENT_BOTTOM_MARGIN */

/* Spacing. */
#define FVLabelGap 8.0         /* METRICS_SPACE_8: a control and its label */
#define FVStackGap 16.0        /* METRICS_SPACE_16: two controls stacked */
#define FVBoxInset 16.0        /* METRICS_SPACE_16: a box's edge and content */
#define FVGroupGap 20.0        /* METRICS_SPACE_20: two groups */

/* Controls. */
#define FVButtonHeight 20.0    /* METRICS_BUTTON_HEIGHT */
#define FVButtonMinWidth 100.0 /* METRICS_BUTTON_MIN_WIDTH */
#define FVButtonGap 12.0       /* METRICS_BUTTON_HORIZ_INTERSPACE */
#define FVFieldHeight 22.0     /* METRICS_TEXT_INPUT_FIELD_HEIGHT */
#define FVCheckHeight 18.0     /* METRICS_RADIO_BUTTON_SIZE */
#define FVCheckSpacing 20.0    /* METRICS_RADIO_BUTTON_LINE_SPACING */

/* A frame in a view of the given height, placed by its distance from the
   view's top: windows here are laid out from the top down. */
static inline NSRect
FVRectFromTop (CGFloat viewHeight, CGFloat x, CGFloat top, CGFloat width, CGFloat height)
{
  return NSMakeRect (x, viewHeight - top - height, width, height);
}

#endif /* FV_METRICS_H */
