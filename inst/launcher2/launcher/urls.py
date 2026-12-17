from django.urls import path
from django.views.generic import RedirectView

from . import views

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
    path("launchers/", views.launchers, name="launchers"),
    path("settings/", views.settings_page, name="settings"),
    path("settings/restart/", views.restart, name="restart"),
]
