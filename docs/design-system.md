# Project Resume Design System

## Goal

Project Resume should feel:

- minimal
- warm
- premium
- calm
- native to macOS
- useful before it is decorative

The app is not supposed to look like a dashboard, admin tool, or generic startup product. It should feel like a focused workspace companion with restrained character.

## Core principles

### 1. Typography leads

Text should do most of the hierarchy work.

- Use size, weight, and spacing before adding pills, dividers, or boxes.
- Titles should feel calm and confident, not loud.
- Helper text should be quiet and secondary.
- Eyebrow labels should be sparse and only used where they improve scanning.

### 2. One surface philosophy

Surfaces should feel related across:

- main window
- sidebar
- notes rail
- sheets
- menu bar popup
- widgets

Use a small number of surface treatments and repeat them consistently.

### 3. Theme color is atmosphere, not paint

The selected theme should create identity through tint and emphasis, not through large aggressive fills.

Good uses:

- selected states
- accent actions
- subtle rails and overlays
- tiny highlights
- onboarding atmosphere

Avoid:

- full sections saturated with theme color
- multiple competing tinted cards on the same screen
- thick colored borders

### 4. Restraint beats detail

When deciding between:

- more components
- more chrome
- more tiny labels

the default answer should be less.

The app should earn complexity only where it improves speed or clarity.

## Visual tone

### Light mode

- warm neutral base, not sterile white
- soft contrast
- very light strokes
- theme tint used sparingly

### Dark mode

- deep themed canvas
- dense but not crushed surfaces
- text stays clean and high contrast
- accent color becomes darker, not brighter

### Texture and atmosphere

- subtle depth is good
- heavy blur stacks are not
- gradients should feel atmospheric, not decorative
- liquid/glass should only appear in true chrome or transition surfaces

## Color rules

### Base layers

Use three layers only:

1. canvas
2. surface
3. elevated surface

Each screen should mostly live inside those three layers.

### Accent rules

- one accent color at a time
- one strong accent action per area
- non-primary actions should usually stay neutral

### Stroke rules

- default strokes should be extremely light
- do not stack stroke + shadow + tint unless the element is very important
- selected states can use a clearer stroke if needed

## Typography scale

### Window / page title

- rounded
- semibold
- large enough to set the tone

### Section eyebrow

- caption
- semibold
- uppercase only when it improves rhythm
- secondary foreground only

### Section title

- headline or title3
- medium or semibold
- never overly bold

### Body

- regular or medium
- readable first

### Utility text

- subheadline / caption
- tertiary when possible

## Spacing system

Use a tighter, more disciplined spacing scale:

- `4`
- `6`
- `8`
- `10`
- `12`
- `14`
- `18`
- `24`
- `30`

Rules:

- do not mix many near-identical values in one area
- major sections should separate by `24-30`
- internal card spacing should usually be `10-14`
- tiny metadata stacks should live at `4-6`

## Component rules

### Sidebar

The sidebar is text-first.

- no project icon badges
- project name first
- metadata second
- retention/favorite are supporting cues only
- selected state should come from structure and tone, not heavy decoration

### Main project view

This is the emotional center of the app.

- keep strong whitespace
- let the project title and actions breathe
- metrics should feel compact and quiet
- avoid turning every section into a card

### New/Edit project sheet

The sheet should feel effortless.

- start with project name
- everything else is optional
- fewer visible controls until needed
- inline actions over heavy toolbar framing
- no settings-window feeling

### Menu bar popup

The popup should feel compact but luxurious.

- dense enough to be useful
- quiet enough to open often
- use one clear hierarchy
- avoid stacked boxed sections unless necessary

### Widgets

Widgets should be:

- typography-first
- useful at a glance
- minimal in content
- free of icon badges

Do not force app-level visual complexity into widgets.

### Empty states

Empty states should:

- be short
- be warm
- show one obvious next step

Avoid overly large illustrations or too much copy.

## Motion rules

### General

Motion should feel like atmosphere and continuity.

- smooth panel transitions
- soft fade and lift
- restrained hover responses
- minimal repeated animation

### Never do

- constant shimmer everywhere
- aggressive bounce
- large generic spring effects
- flashy loading-style animation for decorative elements

### Best uses

- onboarding reveal
- sheet presentation
- notes panel transitions
- menu bar popup polish
- important call-to-action hover states

## Onboarding rules

Onboarding should be:

- one-time
- full-window
- cinematic but short
- useful immediately

The user should be able to:

- create a project
- capture their current session
- skip

If video is used:

- keep it `3-6s`
- no loud autoplay feel
- motion should feel like atmosphere, not a trailer
- sound should be optional and soft

## Practical component guidance

### Inputs

- soft surface fill
- minimal border
- medium corner radius
- no heavy inset shadows

### Cards

- use only where grouping is actually helpful
- prefer fewer larger groupings over many mini cards

### Chips / pills

- reserve for state or single important actions
- avoid using chips to fake hierarchy where text would work

### Buttons

- one primary button per area
- secondaries should often be bordered or borderless
- tertiary actions should be text-led when possible

## Anti-patterns

Avoid these:

- too many card styles in one screen
- overusing accent color
- icon badges as decoration
- generic gray admin-panel borders
- excessive helper text
- using blur as a substitute for layout quality
- trying to make every surface “special”

## Current app direction

The right design direction for Project Resume is:

- warm minimal macOS native
- typography-first
- deep but quiet theming
- sparse highlights
- strong spacing
- subtle motion

## Implementation priorities

When polishing the app, work in this order:

1. layout and spacing
2. typography hierarchy
3. surface consistency
4. accent discipline
5. motion polish
6. decorative details

If a screen still feels wrong after steps 1 through 4, more decoration will usually make it worse.
