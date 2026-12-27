from django.db import migrations, models


class Migration(migrations.Migration):

    dependencies = [
        ('launcher', '0008_comment_pipeline_copies'),
    ]

    operations = [
        migrations.AddField(
            model_name='comment',
            name='profile',
            field=models.TextField(blank=True),
        ),
    ]
