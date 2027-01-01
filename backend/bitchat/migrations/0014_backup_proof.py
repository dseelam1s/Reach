from django.db import migrations, models


class Migration(migrations.Migration):

    dependencies = [
        ('bitchat', '0013_peer_settings_and_reports'),
    ]

    operations = [
        migrations.AddField(
            model_name='bitchatidentity',
            name='backup_proof_hash',
            field=models.CharField(blank=True, max_length=64),
        ),
    ]
