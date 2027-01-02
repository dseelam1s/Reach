from django.db import migrations, models


class Migration(migrations.Migration):
    dependencies = [('bitchat', '0014_backup_proof')]

    operations = [
        migrations.CreateModel(
            name='CallRelayLogin',
            fields=[
                ('id', models.BigAutoField(auto_created=True, primary_key=True, serialize=False, verbose_name='ID')),
                ('username', models.CharField(max_length=255)),
                ('credential', models.CharField(max_length=255)),
                ('expires_at', models.DateTimeField(db_index=True)),
                ('created_at', models.DateTimeField(auto_now_add=True)),
            ],
        ),
    ]
