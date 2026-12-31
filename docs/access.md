# User access and list sharing

A Pupler installation is one shared workspace. Give each person a separate
account. Use **Users → Add user** or open an existing user.
Under **Access**, choose **Full admin** or a preset. Changing an individual
permission switches the form to **Custom**. Save to apply the changes.

For someone helping with groceries, start with **Guest**. Expand **Share lists**,
choose **Contributor** for the shopping list and leave the other lists unshared.
They can check off groceries without changing item names or sharing the list.

## Account permissions

| Preset | Access |
| --- | --- |
| Guest | Can create shopping and todo lists and use lists shared with them. This is the default for new accounts. |
| Family | Guest access plus editing products, inventory and recipes. |
| Member | Family access plus editing receipts, personal time and their own locations. Can view spending reports, projects and clients. |
| Full admin | All modules, everyone's time and locations, user management, integrations, jobs and updates. Private lists still require membership. |

**None** hides a module and blocks its API. **View** allows reads. **Edit**
also allows changes, including deletion, subject to ownership and list roles.
The following rules apply to custom access.

- **Products** includes ingredients and product links. **Inventory** includes
  containers. **Recipes** includes meal planning. **Receipts** includes groups,
  lines and pictures. Records in each of these modules are shared by everyone
  who has access to that module.
- **Spending reports** requires at least View on Receipts. Product statistics
  also require Products and Inventory. A user who can read receipts can see
  their individual amounts even with reports turned off.
- **Personal time** covers only the account's own entries. Editing time requires
  at least View on Projects so the user can assign a project and stop a timer.
  Projects and Clients are shared. Merging projects cannot move another user's
  time or shortcuts without the required access.
- **Locations and tracks** can be disabled, limited to viewing and editing
  one's own records, set to view all, or set to view all and edit one's own.
  Personal access to a track point requires ownership of both the point and
  the track. Only full admins can change someone else's records.

Admins manage users in a signed-in browser. They cannot remove their own
administrator status. An API key inherits its owner's current data permissions
and cannot perform browser-only administration.

## Sharing lists and inviting users

Every new list is private to its creator, who becomes its Manager. A user
needs both access to the module and membership in the specific list. The
account setting caps the role, so **View** makes even a Manager read-only.
Turning access off preserves the memberships. Remove someone from the list
to withdraw that membership permanently.

| List role | What the person can do |
| --- | --- |
| Viewer | Read the list, items and members. |
| Contributor | Also check and uncheck active items or tasks. |
| Editor | Also add, edit, remove and restore items, and archive tasks. |
| Manager | Also rename or delete the list and manage other people's access. |

With **Edit** on the module, any member can hide or show a list for themselves.
Manage existing memberships from the list's sharing controls. A Manager cannot
change their own role or remove themselves there.

When creating a user you can pick roles for lists you manage. To send a
passkey link, open the saved user and choose **Passkeys → Create invite**.
The server needs passkey support. You can include more lists at this step.
Membership starts when you save or create the invite. A link expires after
seven days, works once and replaces any earlier invite for that account.
Send it privately to the intended person.

## Changes and upgrades

The next request from an existing session, API key or [MCP connection](mcp.md)
uses the current account rules. A connected app also needs its own granted
scopes. Restricting the account masks existing scopes. Restoring access can
make those scopes effective again. Edit or revoke the connection to remove
them permanently.

A disconnected device can still display data it already saved. On reconnect
Pupler refreshes access, checks pending writes and keeps rejected changes for
[review](offline.md). A permission change cannot erase copies a person has
already downloaded.

**Review existing users after upgrading.** Older FlexDB databases and SQLite
imports retain prior access. Non-admin accounts initially have **Legacy**,
which adds editing projects and clients and viewing everyone's locations to
Member. Existing list editors become Managers because they already had sharing
rights. This conversion runs once. Assign narrower presets as appropriate.

## Admin API

Use a browser session for `POST /api/users` and `PATCH /api/users/:id`.
Set `is_admin` to `true` for full access. Set it to `false` when demoting an
admin. Demotion defaults to Guest unless rules are supplied. Choose one of
`access_profile` (`guest`, `family`, `member` or `legacy`) and `permissions`.
A permissions object replaces all non-admin rules. Omitted features are off.
Omitting both fields leaves an existing non-admin's rules unchanged.

This example creates a user with viewing access to todos, Contributor access
to shopping list 7, and no other module access.

```json
{
  "name": "Ari",
  "username": "ari",
  "permissions": {
    "todos": "view",
    "shopping_lists": "edit"
  },
  "shared_lists": [
    { "type": "shopping", "list_id": 7, "role": "contributor" }
  ]
}
```

The keys are `shopping_lists`, `todos`, `products`, `inventory`, `recipes`,
`receipts`, `spending`, `time`, `projects`, `clients` and `locations`.
Use `none`, `view` or `edit`. Spending accepts only `none` or `view`.
Locations also accepts `own`. For locations, `edit` means view all and edit own.
Read back the effective rules on the user or at `GET /api/auth/session`.

`POST /api/users/:id/invite` also accepts `shared_lists`. Supply up to 200
new memberships using `shopping` or `todo` and `viewer`, `contributor`, `editor`
or `manager`. If any share fails, the whole request rolls back. MCP uses the
same role names. Direct todo membership API calls keep their numeric codes
of 1 for Viewer, 2 for Editor, 3 for Contributor and 4 for Manager.
