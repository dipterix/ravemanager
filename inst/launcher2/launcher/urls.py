from django.urls import path
from django.views.generic import RedirectView

from . import about_views, config_views, profile_views, views

app_name = "launcher"

urlpatterns = [
    path("", RedirectView.as_view(url="/apps/", permanent=False), name="home"),
    path("apps/", views.apps, name="apps"),
    path("apps/start/", views.start, name="start"),
    path("apps/stop/", views.stop, name="stop"),
    path("apps/delete/", views.delete, name="delete"),
    path("apps/reveal/", views.reveal, name="reveal"),
    path("state/", views.state, name="state"),
    path("logs/<str:kind>/<str:ident>/", views.log, name="log"),
    path("profile/", profile_views.profile_page, name="profile"),
    path("profile/check/", profile_views.profile_check, name="profile_check"),
    path("profile/save/", profile_views.profile_save, name="profile_save"),
    path("profile/save-as/", profile_views.profile_save_as, name="profile_save_as"),
    path("profile/import/", profile_views.profile_import, name="profile_import"),
    path("configuration/", config_views.configuration_page, name="configuration"),
    path("configuration/section/<str:name>/", config_views.section, name="config_section"),
    path("configuration/run/", config_views.run, name="config_run"),
    path("configuration/make-default/", config_views.make_default, name="config_make_default"),
    path("configuration/settings/", config_views.settings_save, name="config_settings"),
    path("configuration/restart/", views.restart, name="restart"),
    path("about/", about_views.about_page, name="about"),
    path("about/modules/", about_views.modules, name="about_modules"),
    path("about/module/<str:ident>/", about_views.module, name="about_module"),
    path("about/open-logs/", about_views.open_logs, name="about_open_logs"),
    path("launchers/", views.launchers, name="launchers"),
    # the old Settings page is the card Launcher settings of Configuration
    path("settings/", RedirectView.as_view(url="/configuration/#launcher_settings",
                                           permanent=False), name="settings"),
]
