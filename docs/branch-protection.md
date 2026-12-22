# Branch protection

The rules for `master` are in
[`.github/rulesets/master.json`](../.github/rulesets/master.json). GitHub
doesn't read that file by itself: a repository admin has to import it, and
import it again after a change.

## Import the ruleset

1. Open [Settings > Rules > Rulesets](https://github.com/personalcyber/fedora-mojo/settings/rules).
2. Click **New ruleset > Import a ruleset** and pick `master.json`.
3. Check the rules, then click **Create**.

To apply a later change, import the new file and delete the old ruleset, or
make the same edit in the web page.

## What it enforces

| Rule | Effect |
| --- | --- |
| Pull request required | No direct pushes to `master`. 0 approvals, because GitHub doesn't let you approve your own pull request. |
| Dismiss stale approvals | A new commit clears earlier approvals. |
| Conversation resolution | Every review comment thread must be resolved before merging. |
| Status check `build` | The image build in [`build.yml`](../.github/workflows/build.yml) must pass, on a branch that is up to date with `master`. |
| Linear history | Squash or rebase merges only, no merge commits. |
| No force pushes or deletion | `master` can't be rewritten or removed. |

- **Emergency bypass:** admins can merge a pull request that breaks these
  rules, but can't push straight to `master`.
- **Up-to-date branches:** after one pull request merges, the others need
  **Update branch** and a new build (about 20 minutes) before they can merge.
- **Renaming the `build` job:** change the check name in the ruleset too, or
  every pull request will wait for a check that never reports. The same
  happens if the workflow gets a `paths` filter that skips a pull request.
- **Adding a second maintainer:** raise the required approvals to 1 and turn
  on code owner review, which uses
  [`.github/CODEOWNERS`](../.github/CODEOWNERS).

## Actions settings

Set these once in
[Settings > Actions > General](https://github.com/personalcyber/fedora-mojo/settings/actions):

- **Approval for running fork pull request workflows from contributors:**
  choose **Require approval for all external contributors**. The other two
  options stop asking once someone has had any change merged.
- **Workflow permissions:** choose **Read repository contents and packages
  permissions**, and leave **Allow GitHub Actions to create and approve pull
  requests** off. Publishing still works, because the `build` job asks for
  `packages: write` itself.

Click **Save** in each section.
