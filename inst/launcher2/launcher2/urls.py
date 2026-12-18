"""URLs of launcher 2: the admin, sign-in, and the launcher's pages."""
from django.contrib import admin
from django.urls import include, path

urlpatterns = [
    path("admin/", admin.site.urls),
    path("accounts/", include("django.contrib.auth.urls")),
    path("", include("launcher.urls")),
]
