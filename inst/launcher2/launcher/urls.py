from django.urls import path
from django.views.generic import RedirectView

from . import about_views, admin_views, config_views, profile_views, views

app_name = "launcher"

urlpatterns = [
    path("", RedirectView.as_view(url="/apps/", permanent=False), name="home"),
    path("apps/", views.apps, name="apps"),
    path("apps/start/", views.start, name="start"),
    path("apps/stop/", views.stop, name="stop"),
    path("apps/stop-all/", views.stop_all, name="stop_all"),
    path("apps/delete/", views.delete, name="delete"),
    path("apps/reveal/", views.reveal, name="reveal"),
    path("switch-user/", views.switch_user, name="switch_user"),
    path("state/", views.state, name="state"),
    path("_session-auth/<str:ident>/", views.session_auth, name="session_auth"),
    path("logs/<str:kind>/<str:ident>/", views.log, name="log"),
    path("admin-tools/", admin_views.admin_tools_page, name="admin_tools"),
    path("admin-tools/user/add/", admin_views.user_add, name="admin_user_add"),
    path("admin-tools/user/<int:pk>/", admin_views.user_edit, name="admin_user"),
    path("admin-tools/user/<int:pk>/active/", admin_views.user_active, name="admin_user_active"),
    path("admin-tools/user/<int:pk>/delete/", admin_views.user_delete, name="admin_user_delete"),
    path("admin-tools/group/add/", admin_views.group_add, name="admin_group_add"),
    path("admin-tools/group/<int:pk>/", admin_views.group_edit, name="admin_group"),
    path("admin-tools/group/<int:pk>/enabled/", admin_views.group_enabled,
         name="admin_group_enabled"),
    path("admin-tools/group/<int:pk>/delete/", admin_views.group_delete,
         name="admin_group_delete"),
    path("admin-tools/settings/", admin_views.settings_save, name="admin_settings"),
    path("admin-tools/https/", admin_views.https_view, name="admin_https"),
    path("admin-tools/https/request/", admin_views.https_request, name="admin_https_request"),
    path("admin-tools/https/update-ip/", admin_views.https_update_ip,
         name="admin_https_update_ip"),
    path("admin-tools/restart/", views.restart, name="restart"),
    # the card RAVE Profile of Admin Tools posts here
    path("profile/check/", profile_views.profile_check, name="profile_check"),
    path("profile/save/", profile_views.profile_save, name="profile_save"),
    path("profile/save-as/", profile_views.profile_save_as, name="profile_save_as"),
    path("profile/import/", profile_views.profile_import, name="profile_import"),
    path("configuration/", config_views.configuration_page, name="configuration"),
    path("configuration/section/<str:name>/", config_views.section, name="config_section"),
    path("configuration/run/", config_views.run, name="config_run"),
    path("configuration/make-default/", config_views.make_default, name="config_make_default"),
    path("about/", about_views.about_page, name="about"),
    path("about/modules/", about_views.modules, name="about_modules"),
    path("about/module/<str:ident>/", about_views.module, name="about_module"),
    path("about/open-logs/", about_views.open_logs, name="about_open_logs"),
    # the old Profile page and Settings page are cards of Admin Tools
    path("profile/", RedirectView.as_view(url="/admin-tools/", query_string=True,
                                          permanent=False), name="profile"),
    path("settings/", RedirectView.as_view(url="/admin-tools/#launcher_settings",
                                           permanent=False), name="settings"),
]
