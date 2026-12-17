from django.urls import path
from django.views.generic import RedirectView

from . import profile_views, views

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
    path("launchers/", views.launchers, name="launchers"),
    path("settings/", views.settings_page, name="settings"),
    path("settings/restart/", views.restart, name="restart"),
]
