# Make a profile allowing portable `RAVE` configurations

Make a profile allowing portable `RAVE` configurations

## Usage

``` r
make_profile(profile = shared_profile(), profile_name = "default")

use_profile(
  profile_name = "default",
  auto_install = TRUE,
  set_config_dir = TRUE,
  set_cache_dir = TRUE
)
```

## Arguments

- profile:

  profile configurations

- profile_name:

  name of the profile; `use_profile` also accepts the path to a profile
  file, and for a name without an extension it looks for the `.yaml`
  file first, then the `.dcf` file

- auto_install:

  whether to automatically install RAVE with the profile; default is
  `TRUE`

- set_config_dir:

  whether to set the environment variable `R_USER_CONFIG_DIR` to a
  folder for the current user under the profile's `share_root`; default
  is `TRUE`. Set it to `FALSE` to keep the `R` configuration folder as
  it is. A profile made by the `RAVE` installer (one with a `build/root`
  field) always keeps it as it is

- set_cache_dir:

  whether to set the environment variable `R_USER_CACHE_DIR` to a folder
  for the current user under the profile's `share_root`; default is
  `TRUE`. Set it to `FALSE` to keep the `R` cache folder as it is. A
  profile made by the `RAVE` installer always keeps it as it is

## Value

`make_profile` returns the path of the profile file. `use_profile`
returns the path of the applied profile invisibly, or `NULL` when the
profile cannot be found or `RAVE` is not installed

## Examples

``` r
if (FALSE) { # \dontrun{

# Make a template profile first. You may edit this profile
# to redirect paths to shared drive, SSD etc.
# Make sure you have the write permissions

make_profile()

# Test and install the profile
use_profile()

# Edit in your .Rprofile via `usethis::edit_r_profile()`
# add this line
ravemanager::use_profile(auto_install = FALSE)

} # }
```
