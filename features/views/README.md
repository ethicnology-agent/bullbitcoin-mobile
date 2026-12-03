# views

The screens of the multiple views of one installation: the list of the views a session opened, creation, renaming, deletion, the background-sync switch of the view in use, and the switcher.

Every build supports several views. The list of views is a developer-mode screen: `ViewsFeature.mount(developerMode:, fallback:)` reads developer mode at every navigation to the route and redirects to `fallback` while it is off. Nothing here decides access. The inventory in `secrets` decides which views a session opened, which view is in use and what each may reach; this member only asks it through the published capability and shows the answer.

Not in this member yet: setting or removing a PIN on a view, moving a seed between views, and the entries in Settings and on the home screen. They arrive with the activation.
